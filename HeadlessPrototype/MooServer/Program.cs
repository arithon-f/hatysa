using System.Reflection;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Runtime.Loader;
using System.Text.Json;
using System.Text.Json.Serialization;
using MooHeadless.Bridge;

namespace MooServer;

internal static class Program
{
    private static readonly string ManagedDir = MooPaths.GameData + "/Managed";
    private static readonly string PatchedDir = Environment.GetEnvironmentVariable("MOO_PATCHED_DIR") ?? MooPaths.Data + "/patched";   // otra carpeta solo para pruebas
    private static readonly string RunWorkDir = MooPaths.Data + "/run";

    private static readonly JsonSerializerOptions JsonOpts = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.Never,
        NumberHandling = JsonNumberHandling.AllowNamedFloatingPointLiterals
    };

    public static int Main(string[] args)
    {
        AssemblyLoadContext.Default.Resolving += ResolveGameAssembly;

        HeadlessUnityBridge.StreamingAssetsPath = MooPaths.GameData + "/StreamingAssets";
        HeadlessUnityBridge.DataPath = MooPaths.GameData;
        HeadlessUnityBridge.PersistentDataPath = RunWorkDir;
        HeadlessUnityBridge.ExtractedResourcesRoot = MooPaths.Extracted + "/Resources";
        HeadlessUnityBridge.VerboseLogs = args.Contains("--verbose");

        // Route ALL Unity/engine diagnostics to stderr so stdout stays 100% pure JSON-RPC lines
        HeadlessUnityBridge.OnLog = (level, msg) =>
        {
            if (level >= 2 || HeadlessUnityBridge.VerboseLogs)
            {
                string tag = level switch { 0 => "LOG", 1 => "WRN", 2 => "ERR", _ => $"L{level}" };
                Console.Error.WriteLine($"[Unity:{tag}] {msg}");
            }
        };
        HeadlessUnityBridge.OnLogException = ex =>
        {
            Console.Error.WriteLine($"[Unity:EXC] {ex.GetType().Name}: {ex.Message}");
        };

        Directory.CreateDirectory(RunWorkDir);
        string srcCfg = Path.Combine(MooPaths.GameRoot, "config.cfg");
        string dstCfg = Path.Combine(RunWorkDir, "config.cfg");
        // Solo si cambió: varios servidores que parten a la vez chocarían al copiarlo
        try
        {
            if (File.Exists(srcCfg) && !(File.Exists(dstCfg) && File.ReadAllBytes(srcCfg).AsSpan().SequenceEqual(File.ReadAllBytes(dstCfg))))
                File.Copy(srcCfg, dstCfg, overwrite: true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)   // en el espejo es un enlace: File.Exists es true aunque el juego no lo tenga
        {
            Console.Error.WriteLine($"[MooServer] config.cfg: {ex.Message}");
        }
        Environment.CurrentDirectory = RunWorkDir;

        return RunServerLoop();
    }

    private static Assembly? ResolveGameAssembly(AssemblyLoadContext ctx, AssemblyName name)
    {
        string patched = Path.Combine(PatchedDir, name.Name + ".dll");
        if (File.Exists(patched))
            return ctx.LoadFromAssemblyPath(patched);

        string candidate = Path.Combine(ManagedDir, name.Name + ".dll");
        if (File.Exists(candidate))
            return ctx.LoadFromAssemblyPath(candidate);

        return null;
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static int RunServerLoop()
    {
        Console.Error.WriteLine($"[MooServer] Booting on .NET {Environment.Version} ({RuntimeInformation.ProcessArchitecture})...");
        var session = new GameSession();
        Console.Error.WriteLine($"[MooServer] Ready. Active mods ({session.ActiveMods.Count}): {string.Join(", ", session.ActiveMods)}");

        string? line;
        while ((line = Console.In.ReadLine()) != null)
        {
            if (string.IsNullOrWhiteSpace(line)) continue;

            JsonElement? id = null;
            try
            {
                using var doc = JsonDocument.Parse(line);
                var root = doc.RootElement;
                if (root.TryGetProperty("id", out var idEl))
                    id = idEl.Clone();
                string method = root.GetProperty("method").GetString() ?? string.Empty;
                JsonElement? @params = root.TryGetProperty("params", out var pEl) ? pEl : null;

                object? result = Dispatch(session, method, @params);
                WriteResponse(new RpcResponse(id, true, result));
                if (method == "shutdown")
                    break;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[MooServer:ERR] {ex}");
                WriteResponse(new RpcResponse(id, false, Error: MensajeParaElJugador(ex)));
            }
        }

        return 0;
    }

    /// Solo las frases que escribió el propio servidor; las del motor o de .NET quedan en el log.
    private static string MensajeParaElJugador(Exception ex) =>
        ex is RpcCodeException
        || (ex.GetType() == typeof(InvalidOperationException) || ex.GetType() == typeof(ArgumentException))
            && ex.TargetSite?.DeclaringType?.Assembly == typeof(Program).Assembly
            ? ex.Message : "Game engine error.";

    private static object? Dispatch(GameSession session, string method, JsonElement? p)
    {
        session.ExigirTurnoAbierto(method);   // en una pausa del turno solo lecturas y respuestas (GameSession.Pendientes.cs)
        session.AutoSaveBeforeDispatch(method);   // autoguardado pendiente + checkpoint al inicio del turno (GameSession.Autosave.cs)
        return method switch
        {
            "ping" => new
            {
                ready = true,
                arch = RuntimeInformation.ProcessArchitecture.ToString(),
                mods = session.ActiveMods,
                modFolders = session.ActiveModFolders,
                loaded = session.IsLoaded,
                turn = session.CurrentTurn
            },
            "load_save" => session.LoadSave(
                GetString(p, "path") ?? GetString(p, "name") ?? throw new ArgumentException("path or name required"),
                GetBool(p, "autoPlay", false),
                GetBool(p, "revealAll", false),
                GetBool(p, "checkMods", false)),
            // new_game, save_game y list_saves van por TryDispatchExtension (GameSession.Partida.cs)
            "get_galaxy_snapshot" => session.GetGalaxySnapshot(GetBool(p, "revealAll", false)),
            "get_star_detail" => session.GetStarDetail(GetRequiredInt(p, "starId"), GetBool(p, "revealAll", false)),
            "get_colony_detail" => session.GetColonyDetail(GetRequiredInt(p, "colonyId")),
            "get_tech_tree" => session.GetTechTree(),
            "move_fleet" => session.MoveFleet(GetRequiredInt(p, "fleetId"), GetRequiredInt(p, "targetNodeId")),
            "colonize_planet" => session.ColonizePlanet(GetRequiredInt(p, "fleetId"), GetRequiredInt(p, "planetId")),
            "set_research" => session.SetResearch(
                GetString(p, "technologyKey") ?? throw new ArgumentException("technologyKey required"),
                GetInt(p, "branch", 0)),
            "queue_production" => session.QueueProduction(
                GetRequiredInt(p, "colonyId"),
                GetString(p, "itemType") ?? throw new ArgumentException("itemType required"),
                GetString(p, "key"),
                GetNullableInt(p, "blueprintId")),
            "cancel_production" => session.CancelProduction(GetRequiredInt(p, "colonyId"), GetRequiredInt(p, "queueIndex")),
            "buy_production" => session.BuyProduction(GetRequiredInt(p, "colonyId")),
            "attack_fleet" => session.AttackFleetAuto(GetRequiredInt(p, "attackerFleetId"), GetNullableInt(p, "defenderFleetId")),
            "end_turn" => session.EndTurn(GetBool(p, "revealAll", false)),
            "shutdown" => new { bye = true },
            _ => session.TryDispatchExtension(method, p, out var extra)
                ? extra
                : throw new InvalidOperationException($"Unknown method: {method}")
        };
    }

    private static void WriteResponse(RpcResponse resp)
    {
        Console.Out.WriteLine(JsonSerializer.Serialize(resp, JsonOpts));
        Console.Out.Flush();
    }

    internal static string? GetString(JsonElement? p, string name) =>
        p.HasValue && p.Value.ValueKind == JsonValueKind.Object && p.Value.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String
            ? v.GetString() : null;

    internal static bool GetBool(JsonElement? p, string name, bool fallback) =>
        p.HasValue && p.Value.ValueKind == JsonValueKind.Object && p.Value.TryGetProperty(name, out var v) && (v.ValueKind == JsonValueKind.True || v.ValueKind == JsonValueKind.False)
            ? v.GetBoolean() : fallback;

    internal static int GetInt(JsonElement? p, string name, int fallback) =>
        p.HasValue && p.Value.ValueKind == JsonValueKind.Object && p.Value.TryGetProperty(name, out var v) && v.TryGetInt32(out var n)
            ? n : fallback;

    internal static int? GetNullableInt(JsonElement? p, string name) =>
        p.HasValue && p.Value.ValueKind == JsonValueKind.Object && p.Value.TryGetProperty(name, out var v) && v.TryGetInt32(out var n)
            ? n : null;

    internal static int GetRequiredInt(JsonElement? p, string name) =>
        GetNullableInt(p, name) ?? throw new ArgumentException($"Integer parameter '{name}' is required.");
}
