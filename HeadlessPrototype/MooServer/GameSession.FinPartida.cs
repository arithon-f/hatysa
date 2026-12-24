using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Notifications;
using Backend.Research;
using Backend.Settlements;

namespace MooServer;

// Fin de partida: victoria, derrota y civilizaciones destruidas, más el registro genérico de mensajes del motor.
//
// El juego original lo resuelve en el cliente (StageGalaxyView.cs:1142, VisualActionsSequencer.cs:687-715,
// StageGalacticCouncilView.End) y empuja UIStateEndGamePopup. Aquí el motor corre con IsServer=true:
//  - MessagePlayerVictorius y MessageCinematicVictory sí llegan (Universe.OnVictoryAchieved los lanza siempre);
//  - MessageCivilizationDestroyed NO (Civilization.Destroy solo lo lanza con !IsServer), así que las civilizaciones
//    destruidas se detectan comparando quién estaba viva antes y después, y el aviso NotificationCivilizationDefeated
//    se agrega a la civilización local en el servidor.
// Universe.OnVictoryAchieved ya deja la partida en modo sandbox (condiciones de victoria apagadas): «seguir jugando»
// solo confirma ese estado en el servidor y suelta el bloqueo de órdenes que impone el popup.

public sealed record EndGameDto(
    string Kind,                 // "victory" | "defeat"
    string VictoryType,          // Excellence | Military | Scientific | Diplomatic | Economic | Antarans ("" en la derrota)
    int WinnerCivId,             // ganador (victoria) o la propia civilización local (derrota)
    bool LocalWon,
    bool LocalAlive,
    bool CanContinue,            // SWFVictoryPopup.Fill: un jugador, y la civilización local sigue viva
    bool Cinematic,              // el original pasa antes por una cinemática 3D (StageCinematicVictoryView)
    string Title,                // <RAZA>_VICTORY_TITLE / _DEFEAT_TITLE
    string Description,          // <RAZA>_VICTORY_<TIPO>_DESCRIPTION / _DEFEAT_DESCRIPTION
    string BannerPath,           // assets/popup_headers/victory_<tipo>.png | defeat.png
    string AudioKey,             // clave de música de Music.csv (VICTORY_<TIPO>); "" si no hay
    string RaceKey,
    string RaceAssetFolder,
    string RaceName,
    string ColorHex,
    string LogoBigPath,
    string ThumbnailPath,
    string ContinueLabel,        // FE_CONTINUE_PLAYING
    string HistoryLabel,         // FE_MATCH_HISTORY
    string BackLabel,            // FE_BACK_TO_MAIN_MENU
    string ContinueNoticeTitle,  // FE_EXTENDED_MATCH_TITLE
    string ContinueNoticeText,   // FE_EXTENDED_MATCH_DESCRIPTION
    string OkLabel,              // POPUP_OK_BUTTON
    int Turn,
    int Year,
    VictoryCinematicDto? VictoryCinematic,   // cinemática previa: la del ganador, también cuando el jugador cayó (null: no lleva)
    string? VoicePath,           // narrador de la pantalla del fin, relativo a extracted/audio (null: la raza no tiene voz)
    string EmperorName,          // el jugador y su puntaje, para encontrarlo en el Salón de la Fama
    int Score);

/// Cinemática 3D del ganador (StageCinematicVictoryView). Solo las victorias que la muestran en el original; la de los
/// antaranos usaba allí un relleno y pasa directo a la pantalla del fin.
public sealed record VictoryCinematicDto(
    string Type,                 // economic | military | scientific
    string Race,                 // raza base: su escena, sus gestos y su voz (extracted/victoria, extracted/audio/victory)
    string Model,                // carpeta del modelo 3D del emperador (el de un mod puede ser propio)
    string RaceName,
    string? VoicePath,
    List<LineaNarracionDto>? Narration,   // subtítulos; la primera línea marca cuándo parte la voz
    string SkipLabel);

/// Civilización mayor destruida (MessageCivilizationDestroyed): la del jugador local es la derrota.
public sealed record CivDestroyedDto(
    int CivId, string Name, string RaceKey, string RaceAssetFolder, string ColorHex, string LogoPath,
    int KillerCivId, string KillerName, bool IsLocal, int Turn);

/// Mensaje del motor de fin de partida tal como llegó (para el RPC endgame_status y las pruebas).
public sealed record EngineMessageDto(string Type, int CivId, string Detail, int Turn);

public sealed record EndGameStatusDto(
    EndGameDto? EndGame,
    bool Pending,                       // popup sin resolver: las órdenes están bloqueadas
    bool Sandbox,                       // las condiciones de victoria ya están apagadas
    List<CivDestroyedDto> CivsDestroyed,   // las del último fin de turno
    List<EngineMessageDto> Messages);      // MessagePlayerVictorius / MessageCinematicVictory / MessageCivilizationDestroyed del turno

public sealed partial class GameSession
{
    // Registro genérico de los mensajes del motor desde el último fin de turno completado. Lo consumen: este archivo y,
    // más adelante, los planetas independientes y el informe de misión de espionaje (leer con MensajesDelTurno<T>()
    // mientras se arma el resultado del turno: FinPartidaCerrarTurno lo vacía justo después).
    private readonly List<Message> _turnMessages = new();
    private const int MaxMensajesTurno = 5000;

    private Universe? _finUniverse;                  // universo al que pertenece el estado de abajo
    private HashSet<int> _finIndependientes = new();   // independientes vivos en el último chequeo
    private HashSet<int> _finVivas = new();          // civilizaciones mayores vivas en el último chequeo
    private EndGameDto? _finPendiente;               // popup sin resolver (null = nada que resolver)
    private List<CivDestroyedDto> _finDestruidas = new();
    private List<EngineMessageDto> _finMensajes = new();
    private bool _finForzado;                        // MOO_FORZAR_FIN ya se aplicó en este universo

    /// Mensajes del motor del turno en curso (desde el último fin de turno completado), del tipo pedido.
    internal List<T> MensajesDelTurno<T>() where T : Message
    {
        lock (_turnMessages) return _turnMessages.OfType<T>().ToList();
    }

    /// OnUniverseMessage lo llama con cada mensaje del motor.
    private void FinPartidaRegistrar(Message msg)
    {
        lock (_turnMessages)
        {
            _turnMessages.Add(msg);
            if (_turnMessages.Count > MaxMensajesTurno) _turnMessages.RemoveRange(0, _turnMessages.Count - MaxMensajesTurno);
        }
    }

    // Órdenes que aún se aceptan con el popup de fin de partida abierto: solo lecturas, las respuestas del popup y
    // cambiar de partida. Ni end_turn ni nada que altere el turno (en la victoria se sigue tras endgame_continue).
    // Se arma al primer uso: _metodosEnPausa vive en otro archivo parcial y el orden de los inicializadores estáticos no está definido.
    private static HashSet<string>? _metodosEnFinPartidaCache;
    private static HashSet<string> MetodosEnFinPartida => _metodosEnFinPartidaCache ??= new HashSet<string>(_metodosEnPausa.Where(m =>
        m is not ("end_turn" or "turn_end" or "council_vote" or "ai_diplomacy_respond" or "ai_diplomacy_counter" or "ai_diplomacy_pending" or "battle_retreat_answer")))
    {
        "endgame_status", "endgame_continue", "antaran_audiences",
        "hall_of_fame", "credits_data", "autosave_config"   // el menú principal al que se vuelve tras el fin: no tocan el universo
    };

    // Reintentos de la respuesta que cerró el turno (se perdió el resultado que traía el fin): pasan el bloqueo, pero su
    // manejador solo devuelve el resultado ya registrado (mismo universo, turno, identificador y decisión). Una orden nueva
    // sigue rechazándose con FinPartidaNegarOrden.
    private static readonly HashSet<string> MetodosReintentoFin = new() { "council_vote", "ai_diplomacy_respond", "ai_diplomacy_counter", "battle_retreat_answer" };

    private string? FinPartidaMotivoBloqueo(string method)
    {
        if (_finPendiente is not { } fin || !ReferenceEquals(_finUniverse, _universe)) return null;
        return fin.Kind == "defeat"
            ? $"The game ended in defeat: return to the main menu or load another game ({method})."
            : $"The game ended in victory: choose to keep playing or return to the main menu ({method}).";
    }

    /// Program.Dispatch lo llama (vía ExigirTurnoAbierto) antes de cada método.
    private void FinPartidaExigir(string method)
    {
        if (FinPartidaMotivoBloqueo(method) is { } motivo && !MetodosEnFinPartida.Contains(method) && !MetodosReintentoFin.Contains(method))
            throw new InvalidOperationException(motivo);
    }

    /// Los manejadores de council_vote y ai_diplomacy_respond la llaman cuando el reintento no coincide con el resultado
    /// registrado: con el fin pendiente es una orden nueva y no se admite.
    private void FinPartidaNegarOrden(string method)
    {
        if (FinPartidaMotivoBloqueo(method) is { } motivo) throw new InvalidOperationException(motivo);
    }

    /// Al seguir jugando, el fin ya resuelto sale de las respuestas guardadas: repetir la del cierre devuelve el mismo
    /// resultado, pero sin volver a abrir el popup.
    private void FinPartidaSoltarRespuestas(Universe u)
    {
        if (_consejoUltimoVoto is { } c && ReferenceEquals(c.U, u) && c.Res.EndGame != null)
            _consejoUltimoVoto = (c.U, c.CouncilId, c.CandidateCivId, c.Abstain, c.Fallback, c.Res with { EndGame = null });
        if (_diploUltimaRespuesta is { } d && ReferenceEquals(d.U, u) && d.Res.Result.EndGame != null)
            _diploUltimaRespuesta = (d.U, d.Res with { Result = d.Res.Result with { EndGame = null } });
        if (_diploUltimaContra is { } k && ReferenceEquals(k.U, u) && k.Res.Result.EndGame != null)
            _diploUltimaContra = (k.U, k.Res with { Result = k.Res.Result with { EndGame = null } });
        if (_retiradaUltima is { } r && ReferenceEquals(r.U, u) && r.Res.EndGame != null)
            _retiradaUltima = r with { Res = r.Res with { EndGame = null } };
    }

    private partial bool TryDispatchFinPartida(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "endgame_status":
                result = FinPartidaEstado();
                return true;

            case "endgame_continue":
            {
                var u = RequireUniverse();
                FinPartidaSincronizar(u);
                if (_finPendiente is not { } fin)
                    throw new InvalidOperationException("There is no pending end of game.");
                if (!fin.CanContinue)
                    throw new InvalidOperationException("You cannot keep playing: your civilization was destroyed.");
                // Como Civilization.OnReportVictory en un jugador: sandbox, sin condiciones de victoria
                u.IsSandboxMode = true;
                _finPendiente = null;
                FinPartidaSoltarRespuestas(u);
                Console.Error.WriteLine($"[MooServer] endgame_continue: sigue la partida en modo sandbox (turno {u.turn}).");
                result = FinPartidaEstado();
                return true;
            }

            default:
                result = null;
                return false;
        }
    }

    private EndGameStatusDto FinPartidaEstado()
    {
        var u = RequireUniverse();
        FinPartidaSincronizar(u);
        return new EndGameStatusDto(_finPendiente, _finPendiente != null, u.IsSandboxMode,
            new List<CivDestroyedDto>(_finDestruidas), new List<EngineMessageDto>(_finMensajes));
    }

    /// Un universo nuevo (load_save, new_game) arranca sin fin pendiente y con las civilizaciones vivas de ahora.
    /// load_save y new_game la llaman al terminar con éxito, antes de aceptar órdenes: así las civilizaciones que caen
    /// (y los MessagePlayerVictorius que lance el motor) durante el primer turno jugable ya cuentan en el primer cierre.
    private void FinPartidaSincronizar(Universe u)
    {
        if (ReferenceEquals(_finUniverse, u)) return;
        _finUniverse = u;
        _finPendiente = null;
        _finForzado = false;
        _finDestruidas = new();
        _finMensajes = new();
        _finVivas = u.MajorCivilizations.Where(c => !c.IsDeleted() && c.IsAlive).Select(c => c.ID).ToHashSet();
        _finIndependientes = u.IndependentCivilizations.Where(c => c.IsAlive).Select(c => c.ID).ToHashSet();
        lock (_turnMessages) _turnMessages.Clear();
    }

    /// Lo que cambia FinPartidaSincronizar, para que PartidaReponer lo devuelva si una carga o una partida nueva falla.
    private sealed record FinEstado(Universe? Uni, HashSet<int> Vivas, EndGameDto? Pendiente, List<CivDestroyedDto> Destruidas,
        List<EngineMessageDto> Mensajes, bool Forzado, List<Message> Registro);

    private FinEstado FinPartidaCapturar()
    {
        lock (_turnMessages)
            return new FinEstado(_finUniverse, new HashSet<int>(_finVivas), _finPendiente, new List<CivDestroyedDto>(_finDestruidas),
                new List<EngineMessageDto>(_finMensajes), _finForzado, new List<Message>(_turnMessages));
    }

    private void FinPartidaReponer(FinEstado e)
    {
        _finUniverse = e.Uni;
        _finVivas = e.Vivas;
        _finPendiente = e.Pendiente;
        _finDestruidas = e.Destruidas;
        _finMensajes = e.Mensajes;
        _finForzado = e.Forzado;
        lock (_turnMessages) { _turnMessages.Clear(); _turnMessages.AddRange(e.Registro); }
    }

    private static readonly System.Reflection.FieldInfo FinTecnologiaDeModulo = typeof(ShipModule).GetField("parentTechnology",
        System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!;

    /// Cada módulo (dato estático) recuerda la tecnología de cada imperio y, con él, su partida completa: unos 35 MB por carga.
    /// Es una caché: GetParentTechnology la vuelve a llenar.
    private static void SoltarPartidasAnteriores(Universe u)
    {
        foreach (var m in SerializedData<ShipModule>.ToArray())
        {
            var d = (Dictionary<Civilization, Technology>)FinTecnologiaDeModulo.GetValue(m)!;
            foreach (var c in d.Keys.Where(c => c.universe != u).ToList()) d.Remove(c);
        }
    }

    /// load_save y new_game, al terminar con éxito y antes de aceptar órdenes.
    private void FinPartidaAlInstalar(Universe u)
    {
        FinPartidaSincronizar(u);
        SoltarPartidasAnteriores(u);
        (_diploPendiente, _diploContexto, _diploAutoRechazar) = (null, null, false);   // la propuesta sin contestar era de la partida anterior
        _asUltimoError = null;   // la falla era de la partida anterior
        GnnAlInstalar(u);
        FinPartidaPruebaAntes(u);
    }

    /// Solo pruebas (MOO_FORZAR_FIN=victory:antes): justo después de cargar o crear la partida, destruye a todos los rivales
    /// como si el jugador los hubiera eliminado en su fase, sin pasar por el estado de fin: el primer end_turn debe notarlo.
    private void FinPartidaPruebaAntes(Universe u)
    {
        if (Environment.GetEnvironmentVariable("MOO_FORZAR_FIN")?.Trim().ToLowerInvariant() != "victory:antes") return;
        var local = RequireLocalCiv();
        var otras = u.MajorCivilizations.Where(c => !c.IsDeleted() && c.IsAlive && c.ID != local.ID).ToList();
        Console.Error.WriteLine($"[MooServer] MOO_FORZAR_FIN=victory:antes: destruyendo {otras.Count} rival(es) antes del primer fin de turno.");
        u.enabledVictoryConditions.Add(Universe.VictoryType.Military);
        u.IsSandboxMode = false;
        foreach (var c in otras) c.Destroy(local, Settlement.LostReason.CivilizationDestroyed);
        u.ProcessMessages();
        _finForzado = true;   // el primer end_turn no vuelve a forzar nada
    }

    /// Al empezar un fin de turno: prepara el estado y aplica MOO_FORZAR_FIN (solo pruebas) por el camino real del motor.
    private void FinPartidaAlIniciarTurno(Universe u, MajorCivilization localCiv)
    {
        FinPartidaSincronizar(u);
        if (_finForzado) return;
        string? modo = Environment.GetEnvironmentVariable("MOO_FORZAR_FIN")?.Trim().ToLowerInvariant();
        if (string.IsNullOrEmpty(modo)) return;
        _finForzado = true;
        var otras = u.MajorCivilizations.Where(c => !c.IsDeleted() && c.IsAlive && c.ID != localCiv.ID).ToList();
        switch (modo)
        {
            case "defeat":
                // Destrucción de la civilización local: Civilization.Destroy (mismo método que usa el combate)
                Console.Error.WriteLine("[MooServer] MOO_FORZAR_FIN=defeat: destruyendo la civilización local con Civilization.Destroy.");
                localCiv.Destroy(otras.FirstOrDefault(), Settlement.LostReason.CivilizationDestroyed);
                break;
            case "victory":
            case "victory:military":
                // Victoria militar: se destruyen las demás civilizaciones mayores y Destroy llama a CheckMilitaryVictoryCondition
                Console.Error.WriteLine($"[MooServer] MOO_FORZAR_FIN={modo}: destruyendo {otras.Count} civilización(es) rival(es) con Civilization.Destroy.");
                u.enabledVictoryConditions.Add(Universe.VictoryType.Military);
                u.IsSandboxMode = false;
                foreach (var c in otras) c.Destroy(localCiv, Settlement.LostReason.CivilizationDestroyed);
                break;
            case "victory:score":
                // Límite de turnos: CheckExcellenceCondition al final de la simulación (gana el mayor puntaje)
                Console.Error.WriteLine("[MooServer] MOO_FORZAR_FIN=victory:score: el límite de turnos cae en este turno.");
                u.enabledVictoryConditions.Add(Universe.VictoryType.Excellence);
                u.IsSandboxMode = false;
                u.ExcellenceVictoryTurnLimit = u.turn + 1;
                break;
            case "victory:council":
                break;   // actúa en el voto del Consejo (FinPartidaForzarVotosConsejo)
            case "victory:antes":
                break;   // actúa al terminar load_save / new_game (FinPartidaPruebaAntes)
            case "defeat:rival":
                // Cae todo el mundo menos un rival, que gana por conquista: su cinemática y después la derrota
                u.enabledVictoryConditions.Add(Universe.VictoryType.Military);
                u.IsSandboxMode = false;
                foreach (var c in otras.Skip(1).Append(localCiv)) c.Destroy(otras[0], Settlement.LostReason.CivilizationDestroyed);
                break;
            case var m when m.Split(':') is ["victory" or "rival", var t] && Enum.TryParse<Universe.VictoryType>(t, true, out var tipo):
                // victory:<tipo> o rival:<tipo> (economic, scientific, diplomatic, antarans…): el motor lo da por ganado
                u.OnVictoryAchieved(m.StartsWith("rival") ? otras[0] : localCiv, tipo);
                break;
            default:
                Console.Error.WriteLine($"[MooServer] MOO_FORZAR_FIN={modo}: valor desconocido (defeat | defeat:rival | victory | victory:military | victory:score | victory:council | victory:antes | victory:<tipo> | rival:<tipo>).");
                break;
        }
    }

    /// Solo pruebas (MOO_FORZAR_FIN=victory:council): antes del voto local, los demás miembros del Consejo repiten su voto por la
    /// civilización local con ActionCouncilVote (la acción real de voto); el escrutinio, ProcessVotes y OnVictoryAchieved los hace el motor.
    private void FinPartidaForzarVotosConsejo(Universe u, Server server, GalacticCouncil gc, MajorCivilization localCiv)
    {
        if (Environment.GetEnvironmentVariable("MOO_FORZAR_FIN")?.Trim().ToLowerInvariant() != "victory:council") return;
        if (gc.candidateA != localCiv && gc.candidateB != localCiv) return;
        foreach (var member in gc.councilMembers.ToList())
        {
            if (member == null || member == localCiv) continue;
            gc.electionResults.Remove(member);   // la IA ya votó al pausarse el turno: se anula y se repite hacia la civilización local
            server.RunAndBroadcast(new ActionCouncilVote(member, localCiv, gc) { senderPlayerID = _localPlayerId });
        }
        Console.Error.WriteLine("[MooServer] MOO_FORZAR_FIN=victory:council: los demás miembros votaron por la civilización local.");
    }

    /// Al armar el resultado de un turno completado: lee los mensajes de fin de partida, detecta las civilizaciones
    /// destruidas y devuelve el popup que corresponde (null si no hay). Después vacía el registro de mensajes.
    private (EndGameDto? EndGame, List<CivDestroyedDto> Destroyed) FinPartidaCerrarTurno(Universe u, MajorCivilization localCiv)
    {
        FinPartidaSincronizar(u);
        var mensajes = new List<EngineMessageDto>();
        EndGameDto? nuevo = null;

        // Destruidas: las que estaban vivas en el último chequeo y ya no (los mensajes del motor no llegan con IsServer=true)
        var destruidas = new List<CivDestroyedDto>();
        var viva = u.MajorCivilizations.Where(c => !c.IsDeleted() && c.IsAlive).Select(c => c.ID).ToHashSet();
        var muertas = _finVivas.Where(id => !viva.Contains(id)).ToList();
        _finVivas = viva;
        foreach (int id in muertas)
        {
            if (u.GetObject(id) is not MajorCivilization civ) continue;
            var killer = civ.destroyedBy > 0 ? u.GetObject(civ.destroyedBy) as Civilization : null;
            destruidas.Add(new CivDestroyedDto(
                civ.ID, LocalizeOrRaw(civ.Name ?? ""), civ.race?.key ?? "", ResolveRaceAssetFolder(civ.race), RaceColorHex(civ.race),
                civ.race?.logo ?? "", killer?.ID ?? -1, killer != null ? LocalizeOrRaw(killer.Name ?? "") : "",
                civ.ID == localCiv.ID, u.turn));
            mensajes.Add(new EngineMessageDto("MessageCivilizationDestroyed", civ.ID, killer != null ? $"killer={killer.ID}" : "killer=-1", u.turn));
            // NotificationCivilizationDefeated: el original la agrega en el cliente (VisualActionsSequencer.cs:707); aquí la agrega el servidor
            if (civ.ID != localCiv.ID)
            {
                try
                {
                    var reason = killer != null ? Settlement.LostReason.CivilizationDestroyed : Settlement.LostReason.LostInCombat;
                    localCiv.AppendNotification(new NotificationCivilizationDefeated(u, civ.ID, killer?.ID ?? -1, reason));
                }
                catch (Exception ex) { Console.Error.WriteLine($"[MooServer] aviso de civilización destruida: {ex.Message}"); }
                if (killer?.ID == localCiv.ID && localCiv.HasRelationshipWith(civ)) _diploAvisos.Add(DiploIADespedida(civ, localCiv));   // GameSession.DiploIA.cs
            }
        }

        // Independientes destruidos: el original avisa si el jugador conoce al planeta o a quien lo destruyó, o si nadie lo atacó
        // (IndependentCivilization.Destroy, solo en el cliente)
        foreach (var ic in u.IndependentCivilizations.Where(c => !c.IsAlive && _finIndependientes.Contains(c.ID)).ToList())
        {
            var quien = ic.destroyedBy > 0 ? u.GetObject(ic.destroyedBy) as Civilization : null;
            int atacante = quien != null && (quien.ID == localCiv.ID || localCiv.HasRelationshipWith(quien)) ? quien.ID : -1;
            int victima = ic.HasMinorRelationshipWith(localCiv) ? ic.ID : -1;
            if (atacante == -1 && victima == -1 && quien != null) continue;
            localCiv.AppendNotification(new NotificationIndependentDestroyed(u, victima, atacante,
                quien == null ? Settlement.LostReason.PlanetDestroyed : Settlement.LostReason.LostInCombat));
        }
        _finIndependientes = u.IndependentCivilizations.Where(c => c.IsAlive).Select(c => c.ID).ToHashSet();

        // Mensajes de victoria capturados (el último manda: Universe.OnVictoryAchieved los lanza de a uno por victoria)
        MessagePlayerVictorius? victoria = null;
        MessageCinematicVictory? cinematica = null;
        foreach (var m in MensajesDelTurno<MessagePlayerVictorius>())
        {
            victoria = m;
            mensajes.Add(new EngineMessageDto("MessagePlayerVictorius", m.CivID, m.victoryType.ToString(), u.turn));
        }
        foreach (var m in MensajesDelTurno<MessageCinematicVictory>())
        {
            cinematica = m;
            mensajes.Add(new EngineMessageDto("MessageCinematicVictory", m.winnerCivilizationID, m.victoryType.ToString(), u.turn));
        }
        foreach (var m in MensajesDelTurno<MessageCivilizationDestroyed>())   // si algún día llega (IsServer=false), no se duplica
            if (!destruidas.Any(d => d.CivId == m.defeatedCivilizationID))
                mensajes.Add(new EngineMessageDto("MessageCivilizationDestroyed", m.defeatedCivilizationID, $"killer={m.killerCivilizationID}", u.turn));

        // Derrota: la civilización local ya no vive (VisualActionsSequencer.cs:697-715)
        if (!localCiv.IsAlive && _finPendiente?.Kind != "defeat")
            nuevo = FinPartidaArmar("defeat", Universe.VictoryType.Military, localCiv, localCiv, false, cinematica, u);
        // Victoria (StageGalaxyView.cs:1142): una victoria militar ajena no abre popup cuando el jugador cae; ahí manda la derrota
        else if (victoria != null && localCiv.IsAlive && _finPendiente == null
            && u.GetObject(victoria.CivID) is MajorCivilization ganador)
            nuevo = FinPartidaArmar("victory", victoria.victoryType, ganador, localCiv, ganador.ID == localCiv.ID, cinematica, u);

        if (nuevo != null)
        {
            _finPendiente = nuevo;
            if (nuevo.Kind == "victory" && nuevo.LocalWon) PartidaHofAgregar(localCiv, u);   // GameSession.Partida.cs
            Console.Error.WriteLine($"[MooServer] Fin de partida: {nuevo.Kind} {nuevo.VictoryType} (ganador civ {nuevo.WinnerCivId}, turno {nuevo.Turn}).");
        }
        _finDestruidas = destruidas;
        _finMensajes = mensajes;
        lock (_turnMessages) _turnMessages.Clear();
        return (_finPendiente, destruidas);
    }

    /// Victoria conseguida con una orden del jugador (la batalla de Antares): el popup sale enseguida, no al cerrar el turno.
    private EndGameDto? FinPartidaTrasOrden(Universe u, MajorCivilization localCiv)
    {
        FinPartidaSincronizar(u);
        if (_finPendiente != null || MensajesDelTurno<MessagePlayerVictorius>().LastOrDefault() is not { } m
            || u.GetObject(m.CivID) is not MajorCivilization ganador) return _finPendiente;
        _finPendiente = FinPartidaArmar("victory", m.victoryType, ganador, localCiv, ganador.ID == localCiv.ID,
            MensajesDelTurno<MessageCinematicVictory>().LastOrDefault(), u);
        if (_finPendiente.LocalWon) PartidaHofAgregar(localCiv, u);
        lock (_turnMessages) _turnMessages.RemoveAll(x => x is MessagePlayerVictorius or MessageCinematicVictory);
        Console.Error.WriteLine($"[MooServer] Fin de partida: victory {_finPendiente.VictoryType} (ganador civ {ganador.ID}, turno {u.turn}).");
        return _finPendiente;
    }

    private EndGameDto FinPartidaArmar(string kind, Universe.VictoryType tipo, MajorCivilization civ, MajorCivilization local, bool localWon, MessageCinematicVictory? cinematica, Universe u)
    {
        string prefijo = (civ.race?.filename ?? "").ToUpperInvariant();
        string tipoUp = tipo.ToString().ToUpperInvariant();
        bool derrota = kind == "defeat";
        string titulo = CouncilLoc(derrota ? $"{prefijo}_DEFEAT_TITLE" : $"{prefijo}_VICTORY_TITLE", derrota ? "Defeat!" : $"{LocalizeOrRaw(civ.Name ?? "")} Victory");
        string descripcion = CouncilLoc(derrota ? $"{prefijo}_DEFEAT_DESCRIPTION" : $"{prefijo}_VICTORY_{tipoUp}_DESCRIPTION", "");
        string banner = derrota ? "assets/popup_headers/defeat.png" : $"assets/popup_headers/victory_{tipo.ToString().ToLowerInvariant()}.png";
        string folder = ResolveRaceAssetFolder(civ.race);
        return new EndGameDto(
            Kind: kind,
            VictoryType: derrota ? "" : tipo.ToString(),
            WinnerCivId: civ.ID,
            LocalWon: localWon,
            LocalAlive: local.IsAlive,
            CanContinue: !derrota && local.IsAlive,
            Cinematic: cinematica != null,
            Title: titulo,
            Description: descripcion,
            BannerPath: banner,
            AudioKey: derrota ? "" : $"VICTORY_{tipoUp}",
            RaceKey: civ.race?.key ?? "",
            RaceAssetFolder: folder,
            RaceName: LocalizeOrRaw(civ.Name ?? ""),
            ColorHex: RaceColorHex(civ.race),
            LogoBigPath: civ.race?.logoBig ?? $"assets/races/{folder}/logo_big.png",
            ThumbnailPath: civ.race?.thumbnail ?? $"assets/races/{folder}/thumbnail.png",
            ContinueLabel: CouncilLoc("FE_CONTINUE_PLAYING", "Continue playing"),
            HistoryLabel: CouncilLoc("FE_MATCH_HISTORY", "Match History"),
            BackLabel: CouncilLoc("FE_BACK_TO_MAIN_MENU", "Back to Main Menu"),
            ContinueNoticeTitle: CouncilLoc("FE_EXTENDED_MATCH_TITLE", "Notice"),
            ContinueNoticeText: CouncilLoc("FE_EXTENDED_MATCH_DESCRIPTION", "The game is decided. You can keep playing, but nobody can win anymore."),
            OkLabel: CouncilLoc("POPUP_OK_BUTTON", "Ok"),
            Turn: u.turn,
            Year: u.CurrentYear,
            VictoryCinematic: FinPartidaCinematica(cinematica, u),
            VoicePath: FinPartidaVoz(civ.race, derrota ? "defeat" : tipo.ToString().ToLowerInvariant()),
            EmperorName: local.EmperorName,
            Score: local.GetScore().GetTotalScore());
    }

    /// StageCinematicVictoryView.MustShowCinematicVictory: la diplomática y la de puntaje no tienen cinemática.
    private VictoryCinematicDto? FinPartidaCinematica(MessageCinematicVictory? m, Universe u)
    {
        if (m?.GetVictoryType() is not (Universe.VictoryType.Economic or Universe.VictoryType.Military or Universe.VictoryType.Scientific)
            || u.GetObject(m.GetWinnerCivilizationID()) is not MajorCivilization ganador) return null;
        string tipo = m.GetVictoryType().ToString().ToLowerInvariant();
        string? voz = FinPartidaVoz(ganador.race, tipo);
        var lineas = voz == null ? null : SerializedData<CinematicSubtitles>.Get(ganador.race.filename.ToUpperInvariant())
            .GetSubScene($"{tipo}_victory")?.GetSubtitleLine("English")?
            .Select(l => new LineaNarracionDto(LocalizeOrRaw(l.GetKey()), l.GetStartTime(), l.GetEndTime())).ToList();
        return new VictoryCinematicDto(tipo, ResolveVoiceAssetFolder(ganador.race).ToLowerInvariant(),
            ResolveRaceAssetFolder(ganador.race).ToLowerInvariant(), LocalizeOrRaw(ganador.Name ?? ""), voz, lineas, LocalizeOrRaw("FE_SKIP"));
    }

    /// Clip del narrador (tools/extraer_victoria.py --voces). Null para las razas de mods y las personalizadas con otro nombre,
    /// porque la voz dice el de la original (como NarracionOrion; el juego calla con toda personalizada).
    private static string? FinPartidaVoz(Backend.Civilizations.RaceType? raza, string tipo)
    {
        if (raza == null || !SerializedData<CinematicSubtitles>.Has(raza.filename?.ToUpperInvariant() ?? "")) return null;
        if (raza.isCustom && !PartidaRazasBase().Any(b => b.filename == raza.filename && LocalizeOrRaw(b.Name) == LocalizeOrRaw(raza.Name))) return null;
        return $"victory/{ResolveVoiceAssetFolder(raza).ToLowerInvariant()}/{tipo}";
    }
}
