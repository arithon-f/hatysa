using System.Diagnostics;
using System.Reflection;
using System.Runtime.CompilerServices;
using Backend.AI;
using Backend.Civilizations;
using Backend.Core;
using Backend.Diplomacy;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.MatchSetup;
using Backend.Notifications;
using Backend.Research;
using Backend.Settlements;
using LZ4s;

namespace MooServer;

public sealed partial class GameSession
{
    // MOO_DEFAULT_SAVES_DIR solo para pruebas: otra carpeta en el papel de la de saves del juego (p. ej. el nombre reservado «default»)
    public static readonly string DefaultSavesDir = Environment.GetEnvironmentVariable("MOO_DEFAULT_SAVES_DIR")
        ?? Environment.GetEnvironmentVariable("MOO_SAVES_DIR")   // así ninguna prueba escribe en los saves del jugador
        ?? MooPaths.UserGame + "/Saves";
    public static readonly string DefaultModsDir = Environment.GetEnvironmentVariable("MOO_MODS_DIR") ?? MooPaths.UserGame + "/Mods";   // MOO_MODS_DIR solo para pruebas

    private readonly Client _client;
    private Server? _server;
    private Universe? _universe;
    private Savegame? _loadedSavegame;
    private int _localPlayerId = -1;
    private readonly List<MessageOnCombat> _turnCombats = new();

    public bool IsLoaded => _universe != null && _server != null;
    public int CurrentTurn => _universe?.turn ?? 0;
    public List<string> ActiveMods => _client.mods.Where(m => m.active).Select(m => m.title).ToList();

    public GameSession()
    {
        // El puntaje de cada turno crea TimelineManager, que sin esto abre ~/Documents: macOS pide permiso y, si se niega, el turno falla
        TimelineManager.JenkinsFolder = DefaultSavesDir;
        // Prevent Telemetry from touching Unity GameObjects
        var telemetryInstField = typeof(Telemetry).GetField("instance", BindingFlags.Static | BindingFlags.NonPublic);
        telemetryInstField?.SetValue(null, RuntimeHelpers.GetUninitializedObject(typeof(Telemetry)));

        // SinglePlayer in-memory packet mode (never loads GOG x86_64 libGalaxy.dylib)
        NetworkLayer.Create();
        NetworkLayer.Get().StartSinglePlayer();

        _client = BootstrapHeadlessClient();
        MooHeadless.Bridge.HeadlessUnityBridge.AutobuildPicker = AdaElegir;   // GameSession.Adaptive.cs
        // El original deja en config.cfg el idioma del Mac; la interfaz está en inglés (es la copia de run/, no el archivo del juego)
        var ui = UserSettings.GetSettings(UserSettings.Type.Interface);
        ui.Set("Language", "en");
        ui.Set("SubtitleLanguage", "en");
        Universe.InitializeGameData();
        AdaAlFinal();   // GameSession.Adaptive.cs
        SanitizeModdedRaces();
        DefinirHyperspaceFlux();   // GameSession.Fallos.cs
        EnlazarExtraccionAvanzada();
        QuitarEventosSinClase();
        ProtoBufModelBuilder.Build();
    }

    private static Client BootstrapHeadlessClient()
    {
        var client = (Client)RuntimeHelpers.GetUninitializedObject(typeof(Client));
        typeof(Client).GetField("self", BindingFlags.Static | BindingFlags.NonPublic)!.SetValue(null, client);
        typeof(Client).GetField("mainThreadId", BindingFlags.Static | BindingFlags.NonPublic)!.SetValue(null, Thread.CurrentThread.ManagedThreadId);
        typeof(Client).GetField("bClientCreated", BindingFlags.Static | BindingFlags.NonPublic)!.SetValue(null, true);
        typeof(Client).GetField("msgSink", BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(client, new MessageSink());
        var rscField = typeof(Client).GetField("resourceShieldConfigs", BindingFlags.Instance | BindingFlags.NonPublic)!;
        rscField.SetValue(client, Activator.CreateInstance(rscField.FieldType));
        client.mods = new List<ModItem>();
        client.config = new ConfigGame();
        client.sessionConfig = new ConfigGame();
        client.availableRaces = new List<string>();
        client.multiplayerAvailable = false;
        client.playTime = Stopwatch.StartNew();

        // Primero la carpeta del instalador (docs/installer.md) y luego la del juego; un mod repetido se toma de la primera
        var carpetas = new[] { Environment.GetEnvironmentVariable("MOO_MODS_DIR") is { Length: > 0 } ? "" : MooPaths.Data + "/ucp-mod", DefaultModsDir }.Where(Directory.Exists).ToList();
        if (carpetas.Count > 0)
        {
            var settings = UserSettings.GetSettings(UserSettings.Type.Mods);
            foreach (var dir in carpetas.SelectMany(Directory.GetDirectories))
            {
                string norm = dir.Replace("\\", "/");
                string title = norm.Substring(norm.LastIndexOf('/') + 1);
                if (client.mods.Any(m => m.title.Equals(title, StringComparison.OrdinalIgnoreCase))) continue;
                string cfgName = title + "(Local)";
                var vals = settings.GetValues(cfgName);
                client.mods.Add(new ModItem
                {
                    publishedID = 0UL,
                    title = title,
                    folder = norm,
                    configName = cfgName,
                    priority = vals.Count == 2 ? int.Parse(vals[0]) : int.MaxValue,
                    active = vals.Count == 2 && bool.Parse(vals[1]),
                    id = title
                });
            }
            client.mods = client.mods.OrderBy(m => m.priority).ToList();
        }
        ApplyModOverrides(client.mods);
        return client;
    }

    private Universe RequireUniverse() => _universe ?? throw new InvalidOperationException("No game loaded. Call load_save or new_game first.");
    private Server RequireServer() => _server ?? throw new InvalidOperationException("No server active. Call load_save or new_game first.");

    private MajorCivilization RequireLocalCiv()
    {
        var u = RequireUniverse();
        var civ = u.GetLocalPlayerCivilization() as MajorCivilization
            ?? u.MajorCivilizations.FirstOrDefault(c => c.playerID == _localPlayerId)
            ?? u.MajorCivilizations.FirstOrDefault()
            ?? throw new InvalidOperationException("Local major civilization not found.");
        return civ;
    }

    public List<SaveFileInfo> ListSaves(string? directory = null)
    {
        string dir = string.IsNullOrWhiteSpace(directory) ? DefaultSavesDir : directory;
        if (!Directory.Exists(dir))
            return new List<SaveFileInfo>();

        var result = new List<SaveFileInfo>();
        foreach (var file in Directory.GetFiles(dir, "*.save").OrderByDescending(File.GetLastWriteTimeUtc))
        {
            var fi = new FileInfo(file);
            int? lastTurn = null;
            string? localRace = null;
            string? version = null;
            int? modCount = null;
            try
            {
                byte[] raw = File.ReadAllBytes(file);
                if (raw.Length >= 4)
                {
                    int outLen = BitConverter.ToInt32(raw, 0);
                    byte[] sgBytes = LZ4Codec.Decode32(raw, 4, raw.Length - 4, outLen);
                    ObjectBase.bSerializingGame = true;
                    using var ms = new MemoryStream(sgBytes);
                    var sg = GameSerializer.FromStream<Savegame>(ms);
                    ObjectBase.bSerializingGame = false;
                    lastTurn = sg.lastTurn;
                    localRace = sg.localRaceKey;
                    version = $"{sg.versionMajor}.{sg.versionMinor} (rev {sg.revision})";
                    modCount = sg.mods?.Count ?? 0;
                }
            }
            catch
            {
                ObjectBase.bSerializingGame = false;
            }
            result.Add(new SaveFileInfo(fi.Name, fi.FullName, fi.Length, fi.LastWriteTimeUtc.ToString("O"), lastTurn, localRace, version, modCount));
        }
        return result;
    }

    /// checkMods: si el save se hizo con otros mods no carga y devuelve el código «mods» con las diferencias (ModsDiferencias).
    public GalaxySnapshot LoadSave(string pathOrName, bool autoPlay = false, bool revealAll = false, bool checkMods = false)
    {
        string fullPath = Path.IsPathRooted(pathOrName) ? pathOrName : Path.Combine(DefaultSavesDir, pathOrName);
        if (!File.Exists(fullPath))
            throw new InvalidOperationException($"The save {Path.GetFileName(fullPath)} no longer exists.");

        // Primero se lee y valida el archivo sin tocar la sesión; desde la deserialización del universo (que necesita las
        // razas y la configuración del save registradas) cualquier fallo repone la partida abierta (PartidaCapturar/Reponer).
        Savegame sg;
        byte[] turnBytes;
        try { (sg, turnBytes) = LoadSaveLeer(fullPath); }
        catch (Exception ex) { throw new InvalidOperationException("This save is damaged and can't be loaded.", ex); }
        string? otrosMods = ModsDiferencias(sg);
        if (checkMods && otrosMods != null) throw new RpcCodeException("mods\n" + otrosMods);

        var previa = PartidaCapturar();
        try
        {
            return LoadSaveInstalar(fullPath, sg, turnBytes, autoPlay, revealAll);
        }
        catch (Exception ex)
        {
            PartidaReponer(previa);
            throw new InvalidOperationException(otrosMods != null ? "This save can't be loaded with the mods that are on now." : "This save could not be loaded.", ex);
        }
    }

    private static (Savegame, byte[]) LoadSaveLeer(string fullPath)
    {
        byte[] raw = File.ReadAllBytes(fullPath);
        if (raw.Length < 4) throw new InvalidDataException($"The save file is truncated: {fullPath}");
        int headerLen = BitConverter.ToInt32(raw, 0);
        byte[] sgBytes = LZ4Codec.Decode32(raw, 4, raw.Length - 4, headerLen);

        // try/finally: un save corrupto no debe dejar el motor en modo serialización
        Savegame sg;
        ObjectBase.bSerializingGame = true;
        try
        {
            using var sgMs = new MemoryStream(sgBytes);
            sg = GameSerializer.FromStream<Savegame>(sgMs);
        }
        finally { ObjectBase.bSerializingGame = false; }

        if (sg?.lastTurnData?.compressedData == null || sg.lastTurnData.uncompressedSize <= 0)
            throw new InvalidDataException($"The save file has no turn data: {fullPath}");
        byte[] turnBytes = new byte[sg.lastTurnData.uncompressedSize];
        int decoded = LZ4Codec.Decode32(sg.lastTurnData.compressedData, 0, sg.lastTurnData.compressedData.Length, turnBytes, 0, sg.lastTurnData.uncompressedSize, knownOutputLength: true);
        if (decoded != sg.lastTurnData.uncompressedSize)
            throw new InvalidOperationException($"LZ4 turn decode mismatch ({decoded} != {sg.lastTurnData.uncompressedSize})");
        return (sg, turnBytes);
    }

    private GalaxySnapshot LoadSaveInstalar(string fullPath, Savegame sg, byte[] turnBytes, bool autoPlay, bool revealAll)
    {
        sg.config?.LoadCustomRaces();
        _client.config = sg.config ?? new ConfigGame();

        Universe loaded;
        ObjectBase.bSerializingGame = true;
        try
        {
            using var uMs = new MemoryStream(turnBytes);
            loaded = GameSerializer.FromStream<Universe>(uMs);
        }
        finally { ObjectBase.bSerializingGame = false; }
        loaded.ExcellenceVictoryTurnLimit = sg.config?.maxTurns ?? 500;
        loaded.CURRENT_VERSION = 1;

        var server = new Server(loaded.gameID ?? Guid.NewGuid().ToString());
        server.config = sg.config ?? server.config;
        loaded.name = "Server";
        loaded.IsServer = true;
        server.universe = loaded;
        server.players = loaded.GetPlayers();

        int humanPlayerId = -1;
        foreach (var kv in server.players)
        {
            if (kv.Value.type == PlayerType.Player && humanPlayerId == -1)
                humanPlayerId = kv.Key;
        }
        if (humanPlayerId == -1 && server.players.Count > 0)
            humanPlayerId = server.players.Keys.First();

        _localPlayerId = humanPlayerId;
        // connectionID no se guarda: sin esto los avisos del servidor al jugador (p. ej. ActionFleetAttackRequest) no llegan (Client.cs lo repone igual)
        if (humanPlayerId != -1) server.players[humanPlayerId].connectionID = NetworkLayer.LocalClientConnectionID;
        loaded.SetLocalPlayerID(humanPlayerId);
        typeof(Client).GetField("universe", BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(_client, loaded);

        var avisos = loaded.civilizations.Select(c => (Civ: c, Lista: c.notifications.ToList(), Id: c.lastNotificationIDAssigned)).ToList();
        loaded.PostInit();
        loaded.AddAIPlayers();
        loaded.PostInitAllObjectsBase();
        // Al ponerse en el mapa, cada colonia y flota vuelve a escanear su alrededor y avisa otra vez de lo que ya conocía
        foreach (var (civ, lista, id) in avisos)
        {
            if (civ.lastNotificationIDAssigned == id) continue;
            var delTurno = civ.notificationHistory[loaded.turn];
            delTurno.RemoveAll(n => n.id > id);
            if (delTurno.Count == 0) civ.notificationHistory.Remove(loaded.turn);   // una lista vacía se guarda como nula y ese save no carga
            civ.notifications = lista;
            civ.lastNotificationIDAssigned = id;
        }
        if (humanPlayerId != -1)
            loaded.EnableAutoPlay(humanPlayerId, autoPlay);
        loaded.isStarted = true;
        loaded.SetMessageListener(new LambdaMessageReceiver(OnUniverseMessage));
        server.SetState(ServerState.PlayersStage);

        _server = server;
        _universe = loaded;
        _loadedSavegame = sg;
        AdaReponerPlantillas(loaded);   // GameSession.Adaptive.cs
        PartidaRelojNuevo(sg.lastTurnStats?.playTime ?? 0);   // TimelineManager.Load: basePlayTime del save
        DrainNetworkPackets();
        ColaCargar(fullPath);   // cola extendida (GameSession.Cola.cs)
        AdaColoniasNuevas(RequireLocalCiv());   // después del .moomac.json, que dice qué colonias ya vio

        PartidaFallaPrueba("load_save");
        var snap = GetGalaxySnapshot(revealAll) with { AutosaveFailed = false };   // esa falla sería de la partida anterior
        _pausa = null;   // la pausa (y su universo) era de la partida anterior
        FinPartidaAlInstalar(loaded);   // sin fallos posibles después: civilizaciones vivas y registro de mensajes de la partida cargada
        return snap;
    }

    public GalaxySnapshot NewGame(
        string raceKey = "race_humans",
        int opponentCount = 5,
        string galaxyModel = "galaxy_circle",
        string galaxySize = "medium_circle_galaxy",
        int? seed = null,
        string difficulty = "difficulty_hard",
        bool autoPlay = false,
        bool revealAll = false)
    {
        var server = new Server(Guid.NewGuid().ToString());
        typeof(Client).GetField("universe", BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(_client, server.universe);

        server.config.InitDefaults();
        server.config.galaxySeed = seed ?? Random.Shared.Next(1, 9999999);
        server.config.galaxyModel = galaxyModel;
        server.config.galaxySize = galaxySize;
        server.config.galaxyAge = "galaxy_average";
        server.config.startPoint = "average";
        server.config.planetaryDensity = "high_planetary_density";
        server.config.difficulty = difficulty;
        server.config.researchSpeed = "research_speed_very_fast";
        server.config.productionSpeed = "production_speed_very_fast";
        server.config.populationGrowthSpeed = "population_growth_speed_very_fast";
        server.config.gameSpeed = "game_pace_user_define";
        server.config.allowPirates = true;
        server.config.allowMonsters = true;
        server.config.allowRandomEvents = false;
        server.config.allowIndependentPlanets = false;
        server.config.useAntaransVictoryCondition = true;
        server.config.maxPlayers = Math.Clamp(opponentCount + 1, 2, 10);
        _client.config = server.config;

        var humanPlayer = new Player(PlayerType.Player)
        {
            ready = true,
            status = PlayerStatus.Connected,
            name = "Player",
            raceKey = raceKey,
            connectionID = NetworkLayer.LocalClientConnectionID,
            isHost = true
        };
        server.players.Add(humanPlayer.playerID, humanPlayer);

        var candidates = server.GetAvailableRaces().Where(r => r != "race_random" && r != raceKey).ToList();
        var rng = new Random(server.config.galaxySeed);
        candidates = candidates.OrderBy(_ => rng.Next()).Take(opponentCount).ToList();
        foreach (var opp in candidates)
            server.CreateAIPlayer(opp, bBroadcast: false);

        server.CreateAIPlayer(PirateCivilization.RACE_KEY, bBroadcast: false);
        server.CreateAIPlayer(MonsterCivilization.RACE_KEY, bBroadcast: false);
        server.CreateAIPlayer(AntaranCivilization.RACE_KEY, bBroadcast: false);
        server.CreateAIPlayer(OrionCivilization.RACE_KEY, bBroadcast: false);

        _localPlayerId = humanPlayer.playerID;
        server.universe.SetLocalPlayerID(humanPlayer.playerID);

        var model = AdvancedGalaxyGenerator.GetGalaxyModel(server.config.galaxyModel, server.config.galaxySize);
        model.GetType().GetMethod("LoadBakedData", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public)!.Invoke(model, null);

        server.CreateUniverse();
        var u = server.universe;
        u.AddAIPlayers();
        u.EnableAutoPlay(humanPlayer.playerID, autoPlay);
        u.isStarted = true;
        u.SetMessageListener(new LambdaMessageReceiver(OnUniverseMessage));
        server.SetState(ServerState.PlayersStage);

        _server = server;
        _universe = u;
        _loadedSavegame = null;
        DrainNetworkPackets();

        return GetGalaxySnapshot(revealAll);
    }

    /// Escribe el par .save + .moomac.json (GameSession.Cola.cs): temporales únicos, la cola primero (con la entrada
    /// anterior como respaldo) y el .save al final, cada paso con rename atómico. Sin overwrite el rename final falla si el
    /// archivo apareció entretanto.
    public object SaveGame(string outputPath, bool overwrite = true)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        // Solo entre turnos: en una pausa (Consejo en PostTurn, propuesta de la IA en AIStageLocked) el turno está a
        // medio terminar y al cargar se forzaría PlayersStage, perdiendo la elección o la propuesta.
        if (server.GetState() != ServerState.PlayersStage)
            throw new InvalidOperationException("A vote, proposal or attack is pending: the turn is only partly finished and cannot be saved.");
        var localCiv = RequireLocalCiv();
        InvNormalizar();   // el save lleva el objetivo del motor en forma canónica (GameSession.Investigacion.cs)

        byte[] rawUniverse;
        ObjectBase.bSerializingGame = true;
        try
        {
            using var ms = GameSerializer.ToStream(u);
            rawUniverse = ms.ToArray();
        }
        finally { ObjectBase.bSerializingGame = false; }

        byte[] compressedUniverse = LZ4Codec.Encode32(rawUniverse, 0, rawUniverse.Length);

        var sg = _loadedSavegame ?? new Savegame();
        sg.versionMajor = u.CURRENT_MAJOR_VERSION;
        sg.versionMinor = u.CURRENT_VERSION;
        sg.revision = u.CURRENT_REVISION_VERSION;
        sg.config = server.config;
        sg.localRaceKey = localCiv.race.key;
        sg.lastTurn = u.turn;
        // TimelineManager.Save: el original lee lastTurnStats.playTime al listar (SWFSaveLoad.FillSaveGames) y al cargar
        long primera = u.GetFirstTimePlayed();
        sg.firstTimePlayed = primera > 0 ? primera : sg.firstTimePlayed > 0 ? sg.firstTimePlayed : DateTime.Now.ToFileTime();
        sg.lastTurnStats = PartidaTurnStats(localCiv);
        sg.lastTimePlayed = DateTime.Now.ToFileTime();
        sg.mods = _client.GetActiveModIDs();
        if (u.IsSandboxMode) sg.flags |= Savegame.Flags.Sandbox;   // TimelineManager.Save
        sg.lastTurnData = new TurnData
        {
            uncompressedSize = rawUniverse.Length,
            compressedData = compressedUniverse
        };

        byte[] rawSave;
        ObjectBase.bSerializingGame = true;
        try
        {
            using var sgMs = GameSerializer.ToStream(sg);
            rawSave = sgMs.ToArray();
        }
        finally { ObjectBase.bSerializingGame = false; }

        byte[] compressedSave = LZ4Codec.Encode32(rawSave, 0, rawSave.Length);
        string fullPath = Path.GetFullPath(Path.IsPathRooted(outputPath) ? outputPath : Path.Combine(DefaultSavesDir, outputPath));
        Directory.CreateDirectory(Path.GetDirectoryName(fullPath)!);
        byte[] fileBytes = new byte[4 + compressedSave.Length];
        BitConverter.GetBytes(rawSave.Length).CopyTo(fileBytes, 0);
        compressedSave.CopyTo(fileBytes, 4);

        string tmpSave = PartidaTemporal(fullPath);
        try
        {
            using (var fs = new FileStream(tmpSave, FileMode.CreateNew, FileAccess.Write)) fs.Write(fileBytes);
            if (!overwrite && File.Exists(fullPath)) throw new RpcCodeException("exists");
            // 1) la cola nueva (lleva la entrada anterior: si el paso 2 falla o se interrumpe, el .save viejo sigue con su cola)
            byte[]? cola = ColaPreparar(fullPath, fileBytes);
            if (cola != null) PartidaEscribirAtomico(ColaRuta(fullPath), cola);
            // 2) el .save
            try { File.Move(tmpSave, fullPath, overwrite); }
            catch (IOException) when (!overwrite && File.Exists(fullPath)) { throw new RpcCodeException("exists"); }
            // 3) sin cola, el auxiliar viejo ya no corresponde (si esto no llega a hacerse, su huella no coincide y se ignora)
            if (cola == null && File.Exists(ColaRuta(fullPath))) File.Delete(ColaRuta(fullPath));
        }
        finally { if (File.Exists(tmpSave)) File.Delete(tmpSave); }

        return new
        {
            path = fullPath,
            turn = u.turn,
            rawBytes = rawUniverse.Length,
            fileBytes = 4 + compressedSave.Length
        };
    }

    public GalaxySnapshot GetGalaxySnapshot(bool revealAll = false)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        AsaltoForzar(u, localCiv);   // solo pruebas (GameSession.Asalto.cs)

        var atWarSet = localCiv.GetCivilizationsAtWarWith().Select(c => c.ID).ToHashSet();
        var civDtos = new List<CivSummary>();
        foreach (var civ in u.Civilizations)
        {
            bool isMajor = civ is MajorCivilization;
            bool isLocal = civ.ID == localCiv.ID;
            bool hasContact = isLocal || localCiv.HasRelationshipWith(civ);
            bool atWar = !isLocal && (atWarSet.Contains(civ.ID) || localCiv.hostiles.Get(civ.index));
            int score = 0;
            if (civ is MajorCivilization mc && mc.IsAlive)
            {
                try { score = mc.GetScore().GetTotalScore(); } catch { score = 0; }
            }
            civDtos.Add(new CivSummary(
                Id: civ.ID,
                Name: civ.Name,
                RaceKey: civ.race?.key ?? "unknown",
                RaceAssetFolder: ResolveRaceAssetFolder(civ.race),
                IsMajor: isMajor,
                IsAlive: civ.IsAlive,
                IsLocal: isLocal,
                ColorHex: RaceColorHex(civ.race),
                HasContactWithLocal: hasContact,
                AtWarWithLocal: atWar,
                ColoniesCount: civ.colonies?.Count ?? 0,
                Population: civ.colonies?.Sum(c => c.Population) ?? 0,
                ShipsCount: civ.fleets?.Where(f => !f.IsDeleted()).Sum(f => f.Ships.Count(s => !s.IsDeleted())) ?? 0,
                TechsCount: civ.research?.completedResearch?.Count ?? 0,
                Score: score
            ));
        }

        var starDtos = new List<StarSummary>();
        var edgeSet = new HashSet<(int, int)>();
        var edges = new List<StarlaneEdge>();

        foreach (var star in u.Stars)
            starDtos.Add(BuildStarSummary(star, localCiv, atWarSet, edgeSet, edges, revealAll));

        var fleetDtos = new List<FleetSummary>();
        var idleFleets = FleetHelper.GetIdleFleets(localCiv).ToHashSet();   // una vez por snapshot
        foreach (var fleet in u.Fleets)
        {
            if (fleet.IsDeleted() || fleet.Ships.Count == 0) continue;
            // Como NavigationNode.GetOrbitingFleets(visibleToCiv): solo las flotas ajenas que tus sensores ven ahora
            if (!FlVisibleOnMap(fleet, localCiv, revealAll))
                continue;
            fleetDtos.Add(BuildFleetSummary(fleet, localCiv, idleFleets));
        }

        var playerDto = BuildPlayerSummary(localCiv);
        HallCerrar(u, localCiv);   // antes de leer los avisos (GameSession.Hallazgos.cs)
        NovMejoras(u, localCiv);
        var notifs = BuildNotifications(localCiv);

        return new GalaxySnapshot(
            Turn: u.turn,
            Year: u.CurrentYear,
            GameId: u.gameID ?? string.Empty,
            LocalCivId: localCiv.ID,
            LocalRaceKey: localCiv.race.key,
            GalaxySizeX: u.sizeX,
            GalaxySizeY: u.sizeY,
            ActiveMods: ActiveMods,
            Player: playerDto,
            Civilizations: civDtos,
            Stars: starDtos,
            Starlanes: edges,
            Fleets: fleetDtos,
            Notifications: notifs,
            Map: MpBuildMap(u, localCiv, revealAll),
            Pending: MpPendientes(localCiv),
            News: MpNovedades(u, localCiv),
            AutosaveFailed: _asUltimoError != null
        );
    }

    /// Resumen de una estrella; suma a `edges` sus rutas que aún no estén en `edgeSet`.
    private static StarSummary BuildStarSummary(Star star, MajorCivilization localCiv, HashSet<int> atWarSet,
        HashSet<(int, int)> edgeSet, List<StarlaneEdge> edges, bool revealAll)
    {
        bool discovered = revealAll || star.WasDiscovered(localCiv);
        bool explored = revealAll || star.IsFullyExplored(localCiv);
        var dom = discovered ? (revealAll ? star.GetDominantCivilization() : star.GetDominantCivilization(localCiv)) : null;

        var connectedIds = new List<int>();
        var naturalSet = star.GetNaturalInterstellarConnections().Select(s => s.ID).ToHashSet();
        foreach (var conn in star.GetInterstellarConnections())
        {
            if (conn == null || conn.ID == star.ID) continue;
            // Solo las rutas que el jugador ya conoce (ambos warpgates descubiertos)
            if (!revealAll && !MpLaneKnown(star, conn, localCiv) && !MpLaneKnown(conn, star, localCiv)) continue;
            connectedIds.Add(conn.ID);
            int a = Math.Min(star.ID, conn.ID);
            int b = Math.Max(star.ID, conn.ID);
            if (edgeSet.Add((a, b)))
            {
                bool isWormhole = !naturalSet.Contains(conn.ID);
                edges.Add(new StarlaneEdge(a, b, isWormhole, MpLaneLocked(star, conn, localCiv)));
            }
        }

        var systemFleets = GetFleetsAtStar(star);
        bool hasPlayerColony = star.CountColonies(localCiv) > 0;
        bool hasPlayerFleet = systemFleets.Any(f => f.owner.ID == localCiv.ID);
        bool hasHostileFleet = discovered && systemFleets.Any(f => f.owner.ID != localCiv.ID && FlVisibleOnMap(f, localCiv, revealAll) && (atWarSet.Contains(f.owner.ID) || localCiv.hostiles.Get(f.owner.index)));

        // De un sistema sin explorar no se sabe cuántos planetas tiene ni que es Orion
        var knownPlanets = discovered ? star.GetPlanets().Where(p => revealAll || p.WasDiscovered(localCiv) || localCiv.GetKnownPlanetData(p) != null).ToList() : new List<Planet>();

        return new StarSummary(
            Id: star.ID,
            Name: discovered ? LocalizeOrRaw(star.Name) : "Unexplored",
            X: star.position.x,
            Y: star.position.y,
            StarTypeKey: star.starType?.key ?? "star_yellow",
            StarTypeName: star.starType?.LocalizedName ?? "Star",
            IsBlackHole: star.IsBlackHole(),
            IsOrion: star.isOrionStar && (revealAll || (localCiv.GetKnownNode(star.ID)?.IsExplored() ?? false)),
            Discovered: discovered,
            Explored: explored,
            DominantCivId: dom?.ID,
            DominantColorHex: dom != null ? RaceColorHex(dom.race) : null,
            PlanetCount: knownPlanets.Count,
            ColonyCount: discovered ? (revealAll ? star.CountColonies() : star.GetPlanets().Count(p => p.HasColony() && (p.Colony.Owner.ID == localCiv.ID || star.IsStarInfoValid(localCiv.index)))) : 0,
            HasPlayerColony: hasPlayerColony,
            HasPlayerFleet: hasPlayerFleet,
            HasHostileFleet: hasHostileFleet,
            ConnectedStarIds: connectedIds,
            NameVisible: revealAll || (localCiv.GetKnownNode(star.ID)?.IsExplored() ?? false) || star.GetMajorCivilizations().Any(c => c.ID == localCiv.ID || localCiv.HasRelationshipWith(c)),
            SensorVisible: revealAll || (localCiv.GetKnownNode(star.ID)?.IsVisible() ?? false),
            LabelColorHex: LabelColor(star, localCiv),
            PlanetDots: knownPlanets.Select(p => p.HasColony() && (revealAll || p.Colony.Owner.ID == localCiv.ID || star.IsStarInfoValid(localCiv.index)) ? RaceColorHex(p.Colony.Owner.race) : "").ToList(),
            PlanetStructures: knownPlanets.Select(p => MpStructureOwner(p, localCiv, revealAll) is { } o ? RaceColorHex(o.race) : "").ToList()
        );
    }

    /// Datos del jugador de la barra superior; también los pide solos player_summary (GameSession.Colonia.cs).
    private PlayerSummary BuildPlayerSummary(MajorCivilization localCiv)
    {
        var u = RequireUniverse();
        var curTech = localCiv.research?.CurrentResearch;
        float resOutput = localCiv.CalculateResearchPoints();
        float resProgress = 0f;
        float resCost = 0f;
        int resTurnsLeft = -1;
        if (curTech != null)
        {
            resCost = curTech.GetCost(u);
            var tn = localCiv.research!.availableTechnologies.FirstOrDefault(t => t.technology == curTech);
            resProgress = tn?.progress ?? 0f;
            resTurnsLeft = resOutput > 0.01f ? Math.Max(1, (int)Math.Ceiling((resCost - resProgress) / resOutput)) : -1;
        }

        RefrescarMultaDeFlota(localCiv);
        float income = localCiv.CalculateTotalIncome();
        float upkeep = localCiv.CalculateTotalUpkeep();

        return new PlayerSummary(
            CivId: localCiv.ID,
            Name: localCiv.Name,
            RaceKey: localCiv.race.key,
            RaceAssetFolder: ResolveRaceAssetFolder(localCiv.race),
            ColorHex: RaceColorHex(localCiv.race),
            Credits: localCiv.billionCredits,
            Income: income,
            Upkeep: upkeep,
            NetIncome: income - upkeep,
            ResearchOutput: resOutput,
            ColoniesCount: localCiv.colonies.Count,
            Population: localCiv.colonies.Sum(c => c.Population),
            FleetsCount: localCiv.fleets.Count(f => !f.IsDeleted()),
            ShipsCount: localCiv.fleets.Where(f => !f.IsDeleted()).Sum(f => f.Ships.Count(s => !s.IsDeleted())),
            CurrentResearchKey: curTech?.key,
            CurrentResearchName: curTech?.Name,
            CurrentResearchIcon: curTech?.icon,
            CurrentResearchProgress: resProgress,
            CurrentResearchCost: resCost,
            CurrentResearchTurnsLeft: resTurnsLeft,
            TaxLevel: localCiv.taxation.ToString(),
            TopBarNetCredits: TopBarNetCredits(localCiv),
            TopBarFleetSupportUsed: localCiv.CalculateTotalFleetSupportCost(),
            TopBarFleetSupportMax: localCiv.CalculateFleetSupport(addPerkBonus: true),
            TopBarFleetPenalty: (int)Math.Ceiling(localCiv.CalculateNetFleetUpkeep(0f)),
            TopBarSecurityLevel: TopBarSecurityLevel(localCiv.GetEmpireSecurity()),
            TopBarResearchPoints: localCiv.CalculateResearchPoints() + TopBarInternalFloat(localCiv.diplomacy, "GetResearchTreatyIncome"),
            TopBarResearchProgress: curTech != null ? localCiv.GetTechCurrentProgress(curTech) : 0f,
            TopBarResearchProjected: curTech != null ? localCiv.GetTechProjectedProgress(curTech) : 0f,
            TopBarResearchEta: curTech != null ? localCiv.GetTechResearchETA(curTech) : -1,
            TopBarTradeableResources: TopBarTradeableResources(localCiv),
            AdvisorAssetFolder: ResolveAdvisorAssetFolder(localCiv.race),
            AdvisorVoiceFolder: ResolveAdvisorVoiceFolder(localCiv.race)
        );
    }

    public StarDetail GetStarDetail(int starId, bool revealAll = false)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var star = u.GetObject<Star>(starId) ?? throw new ArgumentException($"Star {starId} not found.");
        bool discovered = revealAll || star.WasDiscovered(localCiv);

        var atWarSet = localCiv.GetCivilizationsAtWarWith().Select(c => c.ID).ToHashSet();
        var starSummary = BuildStarSummary(star, localCiv, atWarSet, new(), new(), revealAll);

        var planets = new List<PlanetSummary>();
        if (discovered)
        {
            foreach (var p in star.GetPlanets())
            {
                var specials = p.planetaryResources.Keys.Select(r => LocalizeOrRaw(r.name)).ToList();
                var specialIcons = p.planetaryResources.Keys.Select(r => r.icon ?? string.Empty).ToList();
                var col = p.Colony;
                planets.Add(new PlanetSummary(
                    Id: p.ID,
                    Name: LocalizeOrRaw(p.Name),
                    OrbitIndex: p.orbitIndex,
                    OrbitDistance: p.orbitDistance,
                    BiomeKey: p.biome?.key ?? "unknown",
                    BiomeName: LocalizeOrRaw(p.biome?.name ?? "Unknown"),
                    SizeKey: p.Size?.key ?? "unknown",
                    SizeName: LocalizeOrRaw(p.Size?.name ?? "Unknown"),
                    RichnessKey: p.mineralRichness?.key ?? "unknown",
                    RichnessName: LocalizeOrRaw(p.mineralRichness?.name ?? "Unknown"),
                    Gravity: p.gravityLevel.ToString(),
                    MaxPopulation: (int)Math.Round(p.EstimateMaxPopulation(localCiv)),
                    Specials: specials,
                    SpecialIcons: specialIcons,
                    HasColony: col != null,
                    ColonyId: col?.ID,
                    ColonyOwnerCivId: col?.Owner?.ID,
                    ColonyOwnerName: col?.Owner?.Name,
                    ColonyPopulation: col?.Population ?? 0
                ));
            }
        }

        var fleets = GetFleetsAtStar(star)
            .Where(f => FlVisibleOnMap(f, localCiv, revealAll))   // el mismo filtro que snapshot.fleets
            .Select(f => BuildFleetSummary(f, localCiv))
            .ToList();

        return new StarDetail(starSummary, planets, fleets);
    }

    public ColonyDetail GetColonyDetail(int colonyId)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");

        bool isOwn = col.Owner.ID == localCiv.ID;
        float prodOutput = col.GetProductionPoints();
        string shipFolder = ResolveShipAssetFolder(col.Owner.race);

        var structures = col.structures.Select(s => new BuiltStructureDto(
            Key: s.key,
            Name: LocalizeOrRaw(s.GetName()),
            Icon: s.GetIcon(shipFolder, "holographic") ?? string.Empty,
            Upkeep: s.GetUpkeepValue()
        )).ToList();

        var queue = new List<QueueEntryDto>();
        var qItems = col.GetProductionQueueItems();
        for (int i = 0; i < qItems.Count; i++)
        {
            var qi = qItems[i];
            var b = qi.Buildable;
            if (b == null) continue;
            string itemType = b switch
            {
                ColonyStructureType => "structure",
                ShipBlueprint => "ship",
                ColonyProject => "project",
                _ => b.GetTypeAsString()
            };
            int? bpId = b is ShipBlueprint sb ? sb.ID : null;
            float cost = b.GetProductionCost(u);
            float progress = col.GetProductionProgress(b.GetIdentifierAsString());
            int turnsLeft = prodOutput > 0.01f ? Math.Max(1, (int)Math.Ceiling(Math.Max(0f, cost - progress) / prodOutput)) : -1;
            float buyout = b.CanBuy() ? b.GetBuyoutCost(col) : 0f;
            queue.Add(new QueueEntryDto(
                Index: i,
                ItemType: itemType,
                Key: b.GetIdentifierAsString(),
                BlueprintId: bpId,
                Name: LocalizeOrRaw(b.GetName()),
                Icon: b.GetIcon(shipFolder, "holographic") ?? string.Empty,
                Progress: progress,
                Cost: cost,
                TurnsLeft: turnsLeft,
                BuyoutCost: buyout,
                CanBuy: b.CanBuy(),
                Repeat: qi.isRepeating()
            ));
        }

        var availStructs = new List<BuildableDto>();
        var availShips = new List<BuildableDto>();
        var availProjs = new List<BuildableDto>();

        if (isOwn)
        {
            foreach (var s in col.GetAvailableStructures())
            {
                float cost = s.GetProductionCost(u);
                availStructs.Add(new BuildableDto("structure", s.key, null, LocalizeOrRaw(s.GetName()), LocalizeOrRaw(s.GetDescription()), cost, s.GetUpkeepValue(), EstimateTurns(cost, prodOutput), s.GetIcon(shipFolder, "holographic") ?? string.Empty));
            }
            foreach (var ib in col.GetAvailableShips())
            {
                if (ib is not ShipBlueprint bp) continue;
                float cost = bp.GetProductionCost(u);
                availShips.Add(new BuildableDto("ship", bp.GetIdentifierAsString(), bp.ID, LocalizeOrRaw(bp.GetName()), LocalizeOrRaw(bp.GetDescription()), cost, bp.GetUpkeepValue(), EstimateTurns(cost, prodOutput), bp.GetIcon(shipFolder, "holographic") ?? string.Empty));
            }
            foreach (var p in col.GetAvailableProjects())
            {
                float cost = p.GetProductionCost(u);
                availProjs.Add(new BuildableDto("project", p.key, null, LocalizeOrRaw(p.GetName()), LocalizeOrRaw(p.GetDescription()), cost, p.GetUpkeepValue(), EstimateTurns(cost, prodOutput), p.GetIcon(shipFolder, "holographic") ?? string.Empty));
            }
        }

        return new ColonyDetail(
            Id: col.ID,
            PlanetId: col.ColonizedPlanet.ID,
            StarId: col.ColonizedPlanet.homeStar.ID,
            Name: LocalizeOrRaw(col.ColonizedPlanet.Name),
            BiomeKey: col.ColonizedPlanet.biome?.key ?? "unknown",
            OwnerCivId: col.Owner.ID,
            IsPlayerOwned: isOwn,
            Population: col.Population,
            MaxPopulation: (int)Math.Round(col.ColonizedPlanet.EstimateMaxPopulation(col.Owner)),
            FoodOutput: col.GetFoodProduction(),
            NetFood: col.GetNetFoodPoints(),
            ProductionOutput: prodOutput,
            ResearchOutput: col.GetResearchPoints(),
            CreditOutput: col.GetCreditOutput(),
            Upkeep: col.GetBuildingsUpkeep(),
            Morale: col.Morale,
            Strikers: col.Strikers,
            Pollution: col.ColonizedPlanet.Pollution,
            PollutionPerTurn: col.GetPollutionProduced(),
            Structures: structures,
            Queue: queue,
            AvailableStructures: availStructs,
            AvailableShips: availShips,
            AvailableProjects: availProjs
        );
    }

    public TechTreeDto GetTechTree()
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var rc = localCiv.research;
        float resOutput = localCiv.CalculateResearchPoints();

        var completedSet = rc.completedResearch.Select(t => t.key).ToHashSet();
        var availMap = rc.availableTechnologies.ToDictionary(tn => tn.technology.key, tn => tn);
        string? curKey = rc.CurrentResearch?.key;

        var nodes = new List<TechNodeDto>();
        foreach (var tech in SerializedData<Technology>.ToArray())
        {
            if (tech.isHiddenTech) continue;
            string state = completedSet.Contains(tech.key)
                ? "completed"
                : tech.key == curKey
                    ? "researching"
                    : availMap.ContainsKey(tech.key)
                        ? "available"
                        : "locked";

            float progress = availMap.TryGetValue(tech.key, out var tn) ? tn.progress : (state == "completed" ? tech.GetCost(u) : 0f);
            uint cost = tech.GetCost(u);
            int turnsLeft = state == "completed" ? 0 : EstimateTurns(Math.Max(0f, cost - progress), resOutput);
            int selBranch = rc.branchesSelection.TryGetValue(tech, out var b) ? b : 0;

            var unlocks = new List<TechUnlockDto>();
            foreach (var app in tech.GetBaseUnlocks(localCiv))
                unlocks.Add(new TechUnlockDto(app.key, LocalizeOrRaw(app.name), LocalizeOrRaw(app.description), app.icon ?? string.Empty, -1));
            for (int bi = 0; bi < tech.branches.Count; bi++)
            {
                foreach (var app in tech.GetUnlocks(localCiv, bi, includeBaseUnlocks: false))
                    unlocks.Add(new TechUnlockDto(app.key, LocalizeOrRaw(app.name), LocalizeOrRaw(app.description), app.icon ?? string.Empty, bi));
            }

            nodes.Add(new TechNodeDto(
                Key: tech.key,
                Name: LocalizeOrRaw(tech.Name),
                Description: LocalizeOrRaw(tech.Description),
                Icon: tech.icon ?? string.Empty,
                X: tech.x,
                Y: tech.y,
                Cost: cost,
                State: state,
                Progress: progress,
                TurnsLeft: turnsLeft,
                IsBranched: tech.IsBranchedNode(),
                SelectedBranch: selBranch,
                Requires: tech.requires.Select(r => r.key).ToList(),
                Unlocks: unlocks
            ));
        }

        return new TechTreeDto(curKey, resOutput, rc.stockPoints, nodes);
    }

    // --- Player Actions ---

    public FleetSummary MoveFleet(int fleetId, int targetNodeId)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();

        var fleet = u.GetObject<Fleet>(fleetId) ?? throw new ArgumentException($"Fleet {fleetId} not found.");
        if (fleet.owner.ID != localCiv.ID)
            throw new InvalidOperationException("Cannot move a fleet you do not own.");

        var dest = u.GetObject<NavigationNode>(targetNodeId) ?? throw new ArgumentException($"Target node {targetNodeId} not found.");
        var action = new ActionFleetMove(fleet, dest);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();

        return BuildFleetSummary(fleet, localCiv);
    }

    public object ColonizePlanet(int fleetId, int planetId)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();

        var fleet = u.GetObject<Fleet>(fleetId) ?? throw new ArgumentException($"Fleet {fleetId} not found.");
        if (fleet.owner.ID != localCiv.ID)
            throw new InvalidOperationException("Cannot colonize with a fleet you do not own.");

        var planet = u.GetObject<Planet>(planetId) ?? throw new ArgumentException($"Planet {planetId} not found.");
        // Como SWFFleetControl (botón COLONIZE): la flota orbita ese planeta y HasActionColonizeAtNode lo permite
        if (fleet.InTransit() || fleet.orbiting?.ID != planet.ID)
            throw new InvalidOperationException("The fleet must orbit that planet to colonize it.");
        var bps = fleet.Ships.Where(s => !s.IsDeleted() && s.blueprint != null).Select(s => s.blueprint).ToList();
        if (!FleetHelper.HasActionColonizeAtNode(localCiv, planet, bps))
            throw new InvalidOperationException("That planet can't be colonized right now.");
        FlColonize(fleet, localCiv);   // pacto de no colonizar, asentamiento existente y nave colonia (GameSession.Flotas.cs)

        return new
        {
            planetId = planet.ID,
            colonized = planet.HasColony(localCiv),
            colonyId = planet.Colony?.ID
        };
    }

    public TechTreeDto SetResearch(string technologyKey, int branch = 0)
    {
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var tech = SerializedData<Technology>.Get(technologyKey) ?? throw new ArgumentException($"Unknown technology: {technologyKey}");

        var action = new ActionResearch(tech, branch, localCiv.ID, forced: false);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();

        return GetTechTree();
    }

    public ColonyDetail QueueProduction(int colonyId, string itemType, string? key, int? blueprintId)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();

        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        if (col.Owner.ID != localCiv.ID)
            throw new InvalidOperationException("Cannot edit production on a colony you do not own.");
        ColaValidarEncargo(col, itemType, key, blueprintId);   // GameSession.Cola.cs

        GameAction action = itemType.ToLowerInvariant() switch
        {
            "structure" => new QueueStructure(col, SerializedData<ColonyStructureType>.Get(key ?? throw new ArgumentException("structure key required"))
                ?? throw new ArgumentException($"Unknown structure: {key}")),
            "project" => new QueueProject(col, SerializedData<ColonyProject>.Get(key ?? throw new ArgumentException("project key required"))
                ?? throw new ArgumentException($"Unknown project: {key}")),
            "ship" => new QueueShip(col, u.GetObject<ShipBlueprint>(blueprintId ?? throw new ArgumentException("blueprintId required"))
                ?? throw new ArgumentException($"Unknown ship blueprint: {blueprintId}")),
            _ => throw new ArgumentException($"Invalid itemType: {itemType}. Expected structure, ship, or project.")
        };

        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return GetColonyDetail(colonyId);
    }

    public ColonyDetail CancelProduction(int colonyId, int queueIndex)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();

        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        if (col.Owner.ID != localCiv.ID)
            throw new InvalidOperationException("Cannot cancel production on a colony you do not own.");

        var action = new CancelProduction(col, queueIndex);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return GetColonyDetail(colonyId);
    }

    public ColonyDetail BuyProduction(int colonyId)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();

        var col = u.GetObject<Colony>(colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        if (col.Owner.ID != localCiv.ID)
            throw new InvalidOperationException("Cannot buy production on a colony you do not own.");

        var action = new BuyProduction(col);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return GetColonyDetail(colonyId);
    }

    public List<CombatReportDto> AttackFleetAuto(int attackerFleetId, int? defenderFleetId)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();

        var atk = u.GetObject<Fleet>(attackerFleetId) ?? throw new ArgumentException($"Attacker fleet {attackerFleetId} not found.");
        if (atk.owner.ID != localCiv.ID)
            throw new InvalidOperationException("Cannot attack with a fleet you do not own.");
        Fleet? def = defenderFleetId.HasValue ? u.GetObject<Fleet>(defenderFleetId.Value) : null;

        _turnCombats.Clear();
        // Autoresuelto con simulación táctica, como AUTO-RESOLVE del original (GameSession.Combate.cs)
        var action = CbAutoResolveAction(atk.GetFleetGroup(), def?.GetFleetGroup(), default(TacticalProfile));
        action.senderPlayerID = _localPlayerId;
        CbRunAutoResolve(server, action);
        u.ProcessMessages();
        DrainNetworkPackets();

        return MpCombatReports(u, localCiv);
    }

    public EndTurnResult EndTurn(bool revealAll = false)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        // Elección del Consejo sin votar: voto de respaldo y se devuelve el cierre de ESE turno, sin iniciar otro
        // (antes de limpiar los acumuladores del turno en pausa). turn_end devuelve la misma pausa (GameSession.Pendientes.cs).
        if (ConsejoPendiente(u, server)) return ConsejoComoFinDeTurno(CouncilVote(null, abstain: false, fallback: true, revealAll));
        // Propuesta de la IA sin responder: respuesta por defecto (rechazar) y se cierra ese turno (GameSession.DiploIA.cs)
        if (DiploIAPendiente(u)) { _retiradaSinPreguntar = true; return DiploIAResponder(false, ignorada: true, revealAll); }
        // Ataque sin responder: se pelea, y también los demás de este turno (GameSession.Retirada.cs)
        if (RetiradaPendiente(u)) { _retiradaSinPreguntar = _diploAutoRechazar = true; return RetiradaResponder(false, revealAll); }
        RetiradaAlIniciarTurno();

        ColaAlIniciarTurno(localCiv);   // naves con colonos que se repiten (GameSession.Cola.cs)
        NovedadesAlIniciarTurno(u, localCiv);   // comparación de colonias para la franja (GameSession.Novedades.cs)
        InvNormalizar();   // objetivo del motor en forma canónica antes de que el turno procese la investigación (GameSession.Investigacion.cs)
        var sw = Stopwatch.StartNew();
        _turnCombats.Clear();
        _turnColonizations.Clear();
        FinPartidaAlIniciarTurno(u, localCiv);   // universo nuevo y MOO_FORZAR_FIN (GameSession.FinPartida.cs)
        var notifsBefore = (localCiv.notifications ?? new()).Where(n => n != null).Select(n => n.id).ToHashSet();
        DrainNetworkPackets();
        ConsejoAntesDeFinDeTurno(u, server, localCiv);
        var gnnBefore = GnnAntesDeFinDeTurno(u, localCiv);

        // Como Universe.SetPlayerTurnComplete: las flotas propias con órdenes pendientes se mueven al cerrar el turno
        var forceMove = new ForceFleetMovement(localCiv.ID) { senderPlayerID = _localPlayerId };
        server.RunAndBroadcast(forceMove);

        // Execute AI stage + simulation advance, auto-resolving any combat locks against the human player
        // Como Universe.StartAIStage: la IA evalúa fuerzas con los valores de ejército al día
        typeof(Universe).GetMethod("UpdateArmyValues", BindingFlags.Instance | BindingFlags.NonPublic)?.Invoke(u, null);
        if (!EtapaIACortada(server))   // un turno que falló en esta etapa sigue donde quedó: ninguna IA juega dos veces
            foreach (var ai in u.AIPlayers)
            {
                ai.state = AIState.Start;
                ai.iterations = 0;
            }
        server.SetState(ServerState.AIStage);
        DiploIAAlIniciarEtapa(u, server, localCiv);
        AtaqueForzar(u, server, localCiv);   // solo pruebas (GameSession.Retirada.cs)
        return EndTurnEtapaIA(u, server, localCiv, notifsBefore, gnnBefore, sw, revealAll);
    }

    /// Etapa IA y cierre del turno; GameSession.DiploIA.cs la reanuda después de responder una propuesta de la IA.
    private EndTurnResult EndTurnEtapaIA(Universe u, Server server, MajorCivilization localCiv, HashSet<int> notifsBefore,
        GnnTurnSnapshot gnnBefore, Stopwatch sw, bool revealAll)
    {
        int safety = 0, fallosIA = 0;
        while ((server.GetState() == ServerState.AIStage || server.GetState() == ServerState.AIStageLocked) && safety++ < 500)
        {
            if (server.GetState() == ServerState.AIStage)
            {
                try { u.RunAI(); fallosIA = 0; }
                catch (Exception ex) { IAFallo(server, ex, ++fallosIA); }   // GameSession.Fallos.cs
            }

            // Inspect any client packets queued by Server (e.g. ActionFleetAttackRequest for human player!)
            var queuedPackets = DrainNetworkPackets();
            foreach (var pkt in queuedPackets)
            {
                if (pkt is ActionFleetAttackRequest req) _ataques.Enqueue(req);
            }
            // Ataques al jugador: se pelean solos, salvo que pueda retirarse (GameSession.Retirada.cs)
            var ataque = AtaquesAtender(u, server, localCiv, notifsBefore, gnnBefore, sw, revealAll);
            if (ataque != null) return ataque;
            DiploIAProcesarSueltos(u, localCiv);

            if (server.GetState() == ServerState.AIStageLocked)
            {
                // Propuesta de la IA al jugador: el turno queda en pausa hasta que responda (GameSession.DiploIA.cs)
                var pausa = DiploIAAlBloquear(u, server, localCiv, notifsBefore, gnnBefore, sw, revealAll);
                if (pausa != null) return pausa;
                // Release any remaining lock (e.g. AI diplomacy offer) so headless turn never stalls
                DiploIALiberarLocks(u);
                server.SetState(ServerState.AIStage);
            }
        }

        // Elección del Consejo Galáctico (ServerFinishTurn deja el servidor en PostTurn esperando el voto del jugador).
        CouncilElectionDto? pendingCouncil = null;
        if (server.GetState() == ServerState.PostTurn && u.galacticCouncil != null)
        {
            pendingCouncil = ConsejoAlPausarTurno(u, server, localCiv, notifsBefore, revealAll, gnnBefore);
        }
        var st = server.GetState();
        if (pendingCouncil == null && (st == ServerState.PostTurnComplete || (st != ServerState.PlayersStage && st != ServerState.PostTurn)))
        {
            u.ServerFinishTurn();
        }
        u.ProcessMessages();
        DrainNetworkPackets();
        if (pendingCouncil == null) ColaRellenarTodas();   // la cola extendida ocupa los lugares que liberó el turno (GameSession.Cola.cs)
        if (pendingCouncil == null) VicRegistrarTurno();   // cronología de Path to Victory (GameSession.Victoria.cs)
        sw.Stop();

        var combats = MpCombatReports(u, localCiv);
        var fin = pendingCouncil == null ? FinPartidaCerrarTurno(u, localCiv) : default;   // victoria, derrota y civilizaciones destruidas (GameSession.FinPartida.cs)
        if (pendingCouncil == null) AutoSaveAfterTurn(u.turn);   // autoguardado rotativo autosave_1..N, con los avisos del cierre (GameSession.Autosave.cs)
        var snapshot = GetGalaxySnapshot(revealAll);
        var battles = MpBattles(u, localCiv);
        var newResearch = pendingCouncil == null
            ? (localCiv.notifications ?? new()).OfType<NotificationResearchCompleted>().LastOrDefault(n => n.show && !notifsBefore.Contains(n.id) && !HallEsPropio(n))
            : null;

        var res = new EndTurnResult(
            Turn: u.turn,
            Year: u.CurrentYear,
            ElapsedMs: sw.ElapsedMilliseconds,
            Combats: combats,
            Notifications: snapshot.Notifications,
            Snapshot: snapshot,
            Battles: battles,
            GalaxyEvents: MpGalaxyEvents(u, localCiv, battles),
            ResearchCompleted: newResearch != null ? MpResearchCompleted(newResearch.id) : null,
            Council: pendingCouncil,
            Gnn: pendingCouncil == null ? GnnDespuesDeFinDeTurno(u, localCiv, gnnBefore, notifsBefore) : null,
            AiDiplomacy: DiploIAAvisosDelTurno(),
            LeaderPopups: pendingCouncil == null ? LdPopupsDelTurno() : null,
            EndGame: fin.EndGame,
            CivsDestroyed: fin.Destroyed
        );
        if (pendingCouncil != null) PausaGuardar(u, res);   // turn_end repetido devuelve esta misma pausa
        else _pausa = null;   // el turno terminó: se suelta la pausa anterior (GameSession.Pendientes.cs)
        return res;
    }

    // --- Helpers ---

    private void OnUniverseMessage(Message msg)
    {
        FinPartidaRegistrar(msg);   // registro genérico de mensajes del turno (GameSession.FinPartida.cs)
        ColonizarRegistrar(msg);   // colonias nuevas del jugador para la cinemática (GameSession.Colonizar.cs)
        GnnRegistrar(msg);   // asaltos a Antares (GameSession.GnnHistorias.cs)
        if (msg is MessageOnCombat mc)
            _turnCombats.Add(mc);
        else if (msg is Backend.MessageOnPlanetColonized pc)
            _turnColonizations.Add(pc);
        else if (msg is MessageGNNEvent gnn)
            _turnGnnMessages.Add(gnn);
    }

    private static List<Packet> DrainNetworkPackets()
    {
        var nl = NetworkLayer.Get();
        var field = typeof(NetworkLayer).GetField("clientPackets", BindingFlags.Instance | BindingFlags.NonPublic);
        if (field?.GetValue(nl) is List<Packet> list)
        {
            lock (list)
            {
                var copy = new List<Packet>(list);
                list.Clear();
                DiploIAGuardar(copy);   // diplomacia de la IA hacia el jugador (GameSession.DiploIA.cs)
                GnnGuardar(copy);   // resultado de los ataques Antaran (GameSession.GnnHistorias.cs)
                return copy;
            }
        }
        return new List<Packet>();
    }

    private static List<Fleet> GetFleetsAtStar(Star star)
    {
        var result = new List<Fleet>();
        result.AddRange(star.OrbitingFleets.Where(f => !f.IsDeleted()));
        foreach (var p in star.GetPlanets())
            result.AddRange(p.OrbitingFleets.Where(f => !f.IsDeleted()));
        foreach (var wg in star.GetWarpgates())
            result.AddRange(wg.OrbitingFleets.Where(f => !f.IsDeleted()));
        return result;
    }

    // El motor guarda la multa por puntos de mando y no la recalcula cuando el déficit desguaza naves al cerrar el
    // turno, así que la barra anunciaba la multa vieja. El cobro no cambia: OnTurn la recalcula antes de cobrar.
    private static void RefrescarMultaDeFlota(MajorCivilization civ)
    {
        civ.CacheFleetSupportCostReduction();
        civ.CacheNetFleetUpkeep();
    }

    // Mismo cálculo que SWFEmpireTopBar.LoadEmpireData (créditos netos "[+12]")
    private static int TopBarNetCredits(MajorCivilization c)
    {
        float income = c.CalculateTotalIncome();
        float upkeepC = c.CalculateColonyUpKeep() + c.CalculateColonyLogisticsCost();
        float upkeepD = TopBarInternalFloat(c.diplomacy, "GetCreditsUpkeep");
        float upkeepN = c.CalculateNodeDevelopmentUpKeep() + c.CalculateStarbaseLogisticsCost();
        float upkeepE = c.CalculateAgentUpkeep();
        int upkeepL = (int)Math.Ceiling(c.CalculateTotalLeadersUpkeep());
        int netUpkeepF = (int)Math.Ceiling(c.CalculateNetFleetUpkeep(0f));
        return (int)Math.Floor(income) + (int)Math.Ceiling(upkeepC + netUpkeepF + upkeepD + upkeepN + upkeepE + upkeepL);
    }

    // DiplomacyComponent expone estos cálculos como internal
    private static float TopBarInternalFloat(object target, string method) =>
        target.GetType().GetMethod(method, System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public)
            ?.Invoke(target, null) is float f ? f : 0f;

    private static int TopBarSecurityLevel(float rating) =>
        rating == 0f ? 0 : rating < 0.2f ? 1 : rating < 0.4f ? 2 : rating < 0.6f ? 3 : rating < 0.8f ? 4 : 5;

    private static int TopBarTradeableResources(MajorCivilization c)
    {
        SerializedData<PlanetaryResourceType>.ToArray(out var all);
        return all.Where(r => r.isTradeable).Sum(r => c.GetTradeableResourceCount(r));
    }

    private static FleetSummary BuildFleetSummary(Fleet fleet, Civilization localCiv, HashSet<Fleet>? idleFleets = null)
    {
        var orbNode = fleet.orbiting;
        var orbStar = orbNode?.GetStar();
        var destNode = fleet.FinalDestination;
        var destStar = destNode?.GetStar();
        bool inTransit = fleet.InTransit();
        int eta = inTransit ? fleet.GetRemainingETA() : 0;

        string ownerFolder = ResolveRaceAssetFolder(fleet.owner.race);
        string shipFolder = ResolveShipAssetFolder(fleet.owner.race);
        var ships = fleet.Ships.Where(s => !s.IsDeleted()).Select(s => new ShipSummary(
            Id: s.ID,
            BlueprintId: s.blueprint?.ID ?? 0,
            Name: LocalizeOrRaw(s.blueprint?.GetName() ?? "Ship"),
            HullKey: s.blueprint?.hull?.key ?? "unknown",
            Icon: s.blueprint?.GetIcon(shipFolder, "holographic") ?? string.Empty,
            HullIntegrity: s.hullIntegrity,
            Firepower: FleetCombatHelper.GetShipMilitaryFirepower(s),
            CanAttack: s.blueprint?.CanAttack() ?? false,
            CanColonize: s.blueprint?.CanColonize() ?? false
        )).ToList();

        return new FleetSummary(
            Id: fleet.ID,
            OwnerCivId: fleet.owner.ID,
            OwnerName: fleet.owner.Name,
            OwnerRaceAssetFolder: ownerFolder,
            OwnerColorHex: RaceColorHex(fleet.owner.race),
            Name: fleet.ToStringShort(),
            X: fleet.Position.x,
            Y: fleet.Position.y,
            OrbitingNodeId: orbNode?.ID,
            OrbitingStarId: orbStar?.ID,
            InTransit: inTransit,
            DestinationNodeId: destNode?.ID,
            DestinationStarId: destStar?.ID,
            TurnsToArrive: eta,
            ShipCount: ships.Count,
            Firepower: FleetCombatHelper.GetShipMilitaryFirepower(fleet.Ships),
            CanMove: fleet.CanMoveAny(),
            CanColonize: ships.Any(s => s.CanColonize),
            HasMilitary: fleet.HasMilitaryShips(),
            IsPlayerOwned: fleet.owner.ID == localCiv.ID,
            Ships: ships,
            StatusKey: FlStatusKey(fleet),
            IsIdle: fleet.owner.ID == localCiv.ID && (idleFleets ?? FleetHelper.GetIdleFleets(fleet.owner).ToHashSet()).Contains(fleet),
            FlagType: FleetHelper.ExtractShipRank(fleet.Ships.Where(s => !s.IsDeleted()).Select(s => new ShipInfo(s)).ToList()).ToString(),
            OrbitingKind: orbNode != null ? FlNodeKind(orbNode) : null,
            OrbitingPlanetId: (orbNode as Planet)?.ID,
            Route: FlRemainingRoute(fleet),   // también las ajenas a la vista, como FleetIconOrbiter.BuildPathDrawers
            HasPendingOrders: fleet.owner.ID == localCiv.ID && fleet.HasPendingOrders()
        );
    }

    private static CombatReportDto BuildCombatReport(Universe u, MessageOnCombat mc)
    {
        var atkCiv = u.GetObject<Civilization>(mc.attacker.civilizationID);
        var defCiv = u.GetObject<Civilization>(mc.defender.civilizationID);
        var node = u.GetObject<NavigationNode>(mc.targetNavNode);
        var star = node?.GetStar();
        return new CombatReportDto(
            CombatType: mc.combatType.ToString(),
            StarId: star?.ID,
            LocationName: LocalizeOrRaw(node?.Name ?? star?.Name ?? "Deep Space"),
            AttackerCivId: mc.attacker.civilizationID,
            AttackerName: atkCiv?.Name ?? "Unknown",
            DefenderCivId: mc.defender.civilizationID,
            DefenderName: defCiv?.Name ?? "Unknown",
            AttackerWon: MpAttackerWon(mc),   // con simulación táctica mc.attackerWon queda en false (GameSession.Mapa.cs)
            IsStatistical: mc.isStatistical,
            EventCount: mc.tacticalResolution != null ? CbBattleSteps(mc).Count : mc.events?.Count ?? 0   // los mismos pasos que `battles`
        );
    }

    private List<NotificationDto> BuildNotifications(MajorCivilization localCiv)
    {
        var list = new List<NotificationDto>();
        if (localCiv.notifications == null) return list;
        foreach (var n in localCiv.notifications)
        {
            if (n == null || !n.show) continue;
            string desc = string.Empty;
            try { desc = LocalizeOrRaw(n.GetDescription() ?? string.Empty); } catch { }
            NoticeTargetDto? target = null;
            try { target = NovDestino(n); } catch { }
            string title = LocalizeOrRaw(n.title ?? string.Empty);
            // Los avisos de colonia hablan de biomas («Terran»), no de razas; los sucesos ajenos usan ese mismo tema y sí las nombran
            bool ajeno = n is NotificationScripted s && (s.GetNavigationNodeTarget() as Planet)?.Colony?.Owner.ID != localCiv.ID;
            if ((ajeno || n.topic != Notification.Topic.Colony) && localCiv.universe is { } u) (title, desc) = (GnnOcultar(u, localCiv, title), GnnOcultar(u, localCiv, desc));   // GameSession.Gnn.cs
            if (NovEsMejoras(n)) desc = NovDisenosPorMejorar(localCiv);   // GameSession.Novedades.cs
            list.Add(new NotificationDto(
                Id: n.id,
                Title: title,
                Description: desc,
                Topic: n.topic.ToString(),
                Priority: n.priority.ToString(),
                ContextObjectId: n.context.id > 0 ? n.context.id : null,
                Icon: n.icon ?? string.Empty,
                Target: target
            ));
        }
        return list;
    }

    private static int EstimateTurns(float remainingCost, float outputPerTurn)
    {
        if (remainingCost <= 0f) return 0;
        if (outputPerTurn <= 0.01f) return -1;
        return Math.Max(1, (int)Math.Ceiling(remainingCost / outputPerTurn));
    }

    private static string? RaceFolderFromAudioKey(string? audioKey)
    {
        if (string.IsNullOrWhiteSpace(audioKey)) return null;
        string s = audioKey.Trim().ToLowerInvariant();
        if (s.StartsWith("race_advisor_audio_")) s = s["race_advisor_audio_".Length..];
        else if (s.StartsWith("race_audio_")) s = s["race_audio_".Length..];
        return s switch
        {
            "humans" or "human" => "HUMAN",
            "psilons" or "psilon" => "PSILON",
            "meklar" or "meklars" => "MEKLAR",
            "alkari" or "alkaris" => "ALKARI",
            "bulrathi" or "bulrathis" => "BULRATHI",
            "darlok" or "darloks" => "DARLOK",
            "klackon" or "klackons" => "KLACKON",
            "mrrshan" or "mrrshans" => "MRRSHAN",
            "sakkra" or "sakkras" => "SAKKRA",
            "silicoids" or "silicoid" => "SILICOID",
            "terran" or "terrans" => "TERRAN",
            "elerians" or "elerian" => "ELERIAN",
            "gnolam" or "gnolams" => "GNOLAM",
            "trilarians" or "trilarian" => "TRILARIAN",
            "antarans" or "antaran" => "ANTARAN",
            "orions" or "orion" => "ORION",
            _ => null
        };
    }

    private static readonly string ExtractedPersonajesRoot = MooPaths.Extracted + "/personajes";
    private static readonly string ExtractedMentatsRoot = MooPaths.Extracted + "/mentats";

    /// Carpeta base de voz/diálogos/trabajadores/espías (siempre una de las razas base).
    private static string ResolveVoiceAssetFolder(RaceType? race)
    {
        if (race == null) return "UNKNOWN";
        string key = (!string.IsNullOrEmpty(race.stereotype) ? race.stereotype : race.key) ?? "unknown";
        if (key.Contains("_custom")) key = key.Substring(0, key.IndexOf("_custom", StringComparison.Ordinal));
        return key.ToLowerInvariant() switch
        {
            "race_humans" or "race_human" => "HUMAN",
            "race_psilons" or "race_psilon" => "PSILON",
            "race_meklar" => "MEKLAR",
            "race_alkari" => "ALKARI",
            "race_bulrathi" => "BULRATHI",
            "race_darlok" => "DARLOK",
            "race_klackon" => "KLACKON",
            "race_mrrshan" => "MRRSHAN",
            "race_sakkra" => "SAKKRA",
            "race_silicoids" or "race_silicoid" => "SILICOID",
            "race_terran" => "TERRAN",
            "race_elerians" or "race_elerian" => "ELERIAN",
            "race_gnolam" => "GNOLAM",
            "race_trilarians" or "race_trilarian" => "TRILARIAN",
            "race_orions" or "race_orion" => "ORION",
            "race_antarans" or "race_antaran" => "ANTARAN",
            "race_space_pirates" => "SPACE_PIRATE",
            "race_space_monsters" => "SPACE_MONSTER",
            _ when key.StartsWith("race_independent") => "INDEPENDENT",
            _ => RaceFolderFromAudioKey(race.audio) ?? "UNKNOWN"
        };
    }

    /// Carpeta visual del líder 3D y retratos: si la raza trae modelo 3D propio en extracted/personajes/<filename>, se usa ese.
    private static string ResolveRaceAssetFolder(RaceType? race)
    {
        if (race == null) return "UNKNOWN";
        if (!string.IsNullOrEmpty(race.filename) &&
            File.Exists(Path.Combine(ExtractedPersonajesRoot, race.filename.ToLowerInvariant(), "personaje.json")))
            return race.filename;
        return ResolveVoiceAssetFolder(race);
    }

    private static string ResolveShipAssetFolder(RaceType? race) =>
        !string.IsNullOrEmpty(race?.filename) ? race.filename : ResolveRaceAssetFolder(race);

    /// Carpeta visual del Mentat 3D y retrato del asesor: si la raza trae Mentat propio en extracted/mentats/<filename>, se usa ese.
    private static string ResolveAdvisorAssetFolder(RaceType? race)
    {
        if (!string.IsNullOrEmpty(race?.filename) &&
            File.Exists(Path.Combine(ExtractedMentatsRoot, race.filename.ToLowerInvariant(), "personaje.json")))
            return race.filename;
        return ResolveAdvisorVoiceFolder(race);
    }

    /// Carpeta de clips de voz del asesor.
    private static string ResolveAdvisorVoiceFolder(RaceType? race) =>
        RaceFolderFromAudioKey(race?.audioAdvisor) ?? ResolveVoiceAssetFolder(race);

    private static string LabelColor(Star star, Civilization localCiv)
    {
        // El último dueño que vio el jugador; donde no conoce colonias, el real, como los nombres del original
        var dom = star.GetDominantCivilization(localCiv) ?? star.GetDominantCivilization();
        if (dom != null && dom.ID != localCiv.ID && !localCiv.HasRelationshipWith(dom)) dom = null;
        return dom != null ? RaceColorHex(dom.race) : "#FFFFFF";
    }

    private static string RaceColorHex(RaceType? race)
    {
        if (race == null) return "#8899AA";
        return $"#{race.colorR:X2}{race.colorG:X2}{race.colorB:X2}";
    }

    private static string LocalizeOrRaw(string? keyOrText)
    {
        if (string.IsNullOrEmpty(keyOrText)) return string.Empty;
        try
        {
            var loc = Localization.Get();
            if (loc != null && loc.HasKey(keyOrText))
                return loc.GetText(keyOrText);
        }
        catch { }
        return keyOrText;
    }

    private sealed class LambdaMessageReceiver(Action<Message> handler) : IMessageReceiver
    {
        public void OnMessage(Message msg) => handler(msg);
    }
}
