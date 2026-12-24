using System.Text.Json;
using Backend.Core;

namespace MooServer;

// Autoguardado rotativo por turno y punto de control al inicio del turno (revisiones/analisis-mejoras-experiencia.md §1.1).
// Reutiliza SaveGame (par .save + .moomac.json con rename atómico) y nunca escribe «default.save», que el original
// reserva para su propio autoguardado (TimelineManager.Save).
//
// Queda dormido hasta que el cliente llama a autosave_config: así tools/rpc_prueba.py y cualquier prueba que lance
// MooServer a mano nunca escribe en la carpeta de saves real. MOO_NO_AUTOSAVE=1 lo apaga aunque se configure.
// Carpeta: la de autosave_config, si no MOO_SAVES_DIR, si no la de saves del juego (DefaultSavesDir).
//
// autosave_1 es el más nuevo, autosave_2 el anterior, etc. autosave_turnstart guarda el estado del turno antes de la
// primera orden del jugador (se escribe una vez por turno; se rearma al avanzar el turno o al cargar otra partida).

public sealed record AutosaveConfigDto(
    bool Armed,
    bool DisabledByEnvironment,
    int Count,
    bool TurnStartCheckpoint,
    string Directory,
    int? LastAutosaveTurn,
    string? LastAutosavePath,
    int? LastCheckpointTurn,
    string? LastError);

public sealed partial class GameSession
{
    private const int AutosaveMax = 10;
    private const string AutosavePrefijo = "autosave_";
    private const string AutosaveTurnStartNombre = "autosave_turnstart";
    private const string AutosaveNuevoNombre = "autosave_new";   // guardado en curso; pasa a autosave_1 solo si salió bien
    private static readonly bool AutosaveApagadoPorEntorno = Environment.GetEnvironmentVariable("MOO_NO_AUTOSAVE") == "1";

    private bool _asArmado;                // true desde el primer autosave_config
    private int _asCantidad = 3;
    private bool _asTurnStart;
    private string? _asCarpetaElegida;     // autosave_config.directory (absoluta); null = MOO_SAVES_DIR o la del juego

    private Universe? _asVistoU;           // partida que se está siguiendo y el turno en que se empezó a seguir
    private int _asVistoTurno = -1;
    private Universe? _asUltimoU;          // último autoguardado rotativo escrito
    private int _asUltimoTurno = -1;
    private Universe? _asIntentoU;         // último intento (haya salido bien o no): un turno se intenta una sola vez
    private int _asIntentoTurno = -1;
    private string? _asUltimaRuta;
    private Universe? _asCheckpointU;      // último punto de control del inicio del turno
    private int _asCheckpointTurno = -1;
    private string? _asUltimoError;

    private bool AsActivo => _asArmado && !AutosaveApagadoPorEntorno;

    private partial bool TryDispatchAutosave(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "autosave_config": result = AsConfigurar(p); return true;
            default: result = null; return false;
        }
    }

    /// autosave_config { count?: 0..10, turnStartCheckpoint?: bool, directory?: string ("" vuelve a la carpeta por defecto) }.
    /// Sin parámetros solo arma el autoguardado con lo actual y devuelve la configuración.
    private AutosaveConfigDto AsConfigurar(JsonElement? p)
    {
        if (p.HasValue && p.Value.ValueKind == JsonValueKind.Object)
        {
            var o = p.Value;
            if (o.TryGetProperty("count", out var c) && c.ValueKind == JsonValueKind.Number)
            {
                int n = c.GetInt32();
                if (n < 0 || n > AutosaveMax) throw new ArgumentException($"count must be between 0 and {AutosaveMax}.");
                _asCantidad = n;
            }
            if (o.TryGetProperty("turnStartCheckpoint", out var t) && (t.ValueKind == JsonValueKind.True || t.ValueKind == JsonValueKind.False))
                _asTurnStart = t.GetBoolean();
            if (o.TryGetProperty("directory", out var d))
            {
                string? dir = d.ValueKind == JsonValueKind.String ? d.GetString() : null;
                _asCarpetaElegida = string.IsNullOrWhiteSpace(dir) ? null : PartidaCarpeta(dir);   // valida que sea absoluta
            }
        }
        _asArmado = true;
        // Desde ahora se sigue la partida abierta: su turno actual no cuenta como «turno terminado»
        if (_universe != null && !ReferenceEquals(_asVistoU, _universe)) { _asVistoU = _universe; _asVistoTurno = _universe.turn; }
        return AsDto();
    }

    private AutosaveConfigDto AsDto() => new(
        Armed: _asArmado,
        DisabledByEnvironment: AutosaveApagadoPorEntorno,
        Count: _asCantidad,
        TurnStartCheckpoint: _asTurnStart,
        Directory: AsCarpeta(),
        LastAutosaveTurn: _asUltimoTurno >= 0 ? _asUltimoTurno : null,
        LastAutosavePath: _asUltimaRuta,
        LastCheckpointTurn: _asCheckpointTurno >= 0 ? _asCheckpointTurno : null,
        LastError: _asUltimoError);

    private string AsCarpeta()
    {
        if (_asCarpetaElegida != null) return _asCarpetaElegida;
        string? env = Environment.GetEnvironmentVariable("MOO_SAVES_DIR");
        if (!string.IsNullOrWhiteSpace(env) && Path.IsPathRooted(env.Trim())) return PartidaCarpeta(env.Trim());
        return DefaultSavesDir;
    }

    private static string AsRuta(string dir, string nombre)
    {
        if (nombre.Trim().Equals("default", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("default.save is reserved for the original game's autosave.");
        return Path.Combine(dir, nombre + ".save");
    }

    /// Sigue la partida abierta: con otra partida (load_save, new_game) se rearma todo sin guardar; si el turno avanzó
    /// y el fin de turno no dejó autoguardado (p. ej. el turno lo cerró el voto del Consejo), lo escribe ahora.
    private void AsSeguirPartida()
    {
        var u = _universe;
        if (u == null) return;
        if (!ReferenceEquals(_asVistoU, u))
        {
            _asVistoU = u;
            _asVistoTurno = u.turn;
            return;
        }
        if (u.turn > _asVistoTurno && !(ReferenceEquals(_asUltimoU, u) && _asUltimoTurno == u.turn))
            AutoSaveAfterTurn(u.turn);
    }

    /// Fin de turno: escribe el turno nuevo aparte y, solo si salió bien, rota autosave_N (y su .moomac.json) y lo deja en
    /// autosave_1. Un guardado fallido (disco lleno, sin permiso) no toca los anteriores ni se reintenta en el mismo turno.
    /// Nunca lanza.
    private void AutoSaveAfterTurn(int turn)
    {
        var u = _universe;
        if (u == null || !AsActivo) return;
        if (!ReferenceEquals(_asVistoU, u)) { _asVistoU = u; _asVistoTurno = turn; }
        if (_asCantidad <= 0) return;
        if (u.GetLocalPlayerCivilization() is not { IsAlive: true }) return;   // Client.OnNewTurn: una derrota no pisa el último turno jugable
        if (ReferenceEquals(_asIntentoU, u) && _asIntentoTurno == turn) return;   // ya guardado (o fallido) este turno
        string? nuevo = null;
        try
        {
            if (_server?.GetState() != ServerState.PlayersStage) return;   // pausa del Consejo o la IA: se guarda al cerrarla
            string dir = AsCarpeta();
            _asIntentoU = u;
            _asIntentoTurno = turn;
            Directory.CreateDirectory(dir);
            nuevo = AsRuta(dir, AutosaveNuevoNombre);
            SaveGame(nuevo, overwrite: true);
            if (!ReferenceEquals(_asUltimoU, u)) AsConservarOtra(AsRuta(dir, AutosavePrefijo + 1), nuevo);
            // Los que sobran si se bajó la cantidad, y el más viejo, salen; el resto sube un lugar
            for (int i = AutosaveMax; i >= _asCantidad; i--) AsBorrarPar(AsRuta(dir, AutosavePrefijo + i));
            for (int i = _asCantidad - 1; i >= 1; i--) AsMoverPar(AsRuta(dir, AutosavePrefijo + i), AsRuta(dir, AutosavePrefijo + (i + 1)));
            string ruta = AsRuta(dir, AutosavePrefijo + 1);
            AsMoverPar(nuevo, ruta);
            _asUltimoU = u;
            _asUltimoTurno = turn;
            _asUltimaRuta = ruta;
            _asVistoTurno = turn;
            _asUltimoError = null;
            Console.Error.WriteLine($"[autosave] turn {turn} -> {ruta}");
        }
        catch (Exception ex)
        {
            _asUltimoError = ex.Message;
            Console.Error.WriteLine($"[autosave] turn {turn} not saved: {ex.GetType().Name}: {ex.Message}");
            try { if (nuevo != null) AsBorrarPar(nuevo); } catch { }
        }
    }

    /// Si `ruta` es el autoguardado de otra partida, lo copia con un nombre normal antes de que la rotación lo pise. No copia si esa
    /// partida ya tiene un save normal más nuevo o la copia ya existe; nunca pisa un archivo. Si falla lanza, y este turno no se rota.
    private static void AsConservarOtra(string ruta, string nuevo)
    {
        string dir = Path.GetDirectoryName(ruta)!;
        var saves = PartidaListarSaves(dir);
        var otra = saves.FirstOrDefault(s => s.Path == ruta);
        if (otra is not { Readable: true, LastTimePlayed: { } jugada } || otra.FirstTimePlayed == saves.First(s => s.Path == nuevo).FirstTimePlayed) return;
        if (saves.Any(s => s.Readable && s.FirstTimePlayed == otra.FirstTimePlayed && s.LastTurn >= otra.LastTurn && s.LastTimePlayed is { } t
            && DateTimeOffset.Parse(t) >= DateTimeOffset.Parse(jugada) && !s.Name.StartsWith("autosave", StringComparison.OrdinalIgnoreCase) && s.Name != "default.save")) return;
        string nombre = $"{otra.RaceName ?? "Save"}-{DateTimeOffset.Parse(jugada):yyyyMMdd}-{otra.LastTurn} (last autosave)".Replace('/', '-');
        string destino = AsRuta(dir, nombre);
        for (int i = 2; File.Exists(destino) || File.Exists(ColaRuta(destino)); i++) destino = AsRuta(dir, $"{nombre} {i}");
        // Primero la cola y al final el .save, completo desde que aparece: así la copia nunca queda a medias en la lista
        if (File.Exists(ColaRuta(ruta))) File.Copy(ColaRuta(ruta), ColaRuta(destino));
        string tmp = PartidaTemporal(destino);
        try { File.Copy(ruta, tmp); File.Move(tmp, destino); }
        catch { File.Delete(tmp); File.Delete(ColaRuta(destino)); throw; }
        Console.Error.WriteLine($"[autosave] kept the previous game: {destino}");
    }

    /// Punto de control del inicio del turno: autosave_turnstart antes de la primera orden del turno. Nunca lanza.
    private void AutoSaveTurnStartIfNeeded()
    {
        var u = _universe;
        if (u == null || !AsActivo || !_asTurnStart) return;
        if (ReferenceEquals(_asCheckpointU, u) && _asCheckpointTurno == u.turn) return;
        if (_server?.GetState() != ServerState.PlayersStage) return;
        // Se marca aunque falle: no se reintenta en cada orden del mismo turno
        _asCheckpointU = u;
        _asCheckpointTurno = u.turn;
        try
        {
            string dir = AsCarpeta();
            Directory.CreateDirectory(dir);
            string ruta = AsRuta(dir, AutosaveTurnStartNombre);
            SaveGame(ruta, overwrite: true);
            Console.Error.WriteLine($"[autosave] turn-start checkpoint {u.turn} -> {ruta}");
        }
        catch (Exception ex)
        {
            _asUltimoError = ex.Message;
            Console.Error.WriteLine($"[autosave] turn-start checkpoint {u.turn} not saved: {ex.GetType().Name}: {ex.Message}");
        }
    }

    /// Gancho para Program.Dispatch (después de ExigirTurnoAbierto): sigue la partida y, si el método es una orden del
    /// jugador, escribe el punto de control del turno antes de ejecutarla. Nunca lanza.
    public void AutoSaveBeforeDispatch(string method)
    {
        if (!AsActivo) return;
        try
        {
            AsSeguirPartida();
            if (AsEsOrden(method)) AutoSaveTurnStartIfNeeded();
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[autosave] {method}: {ex.GetType().Name}: {ex.Message}");
        }
    }

    // Métodos que no cambian la partida (o que la reemplazan) y no disparan el punto de control. Cualquier otro cuenta
    // como orden: si una lectura se toma por orden, el punto de control solo se escribe antes (con el mismo estado).
    private static readonly HashSet<string> AsNoOrdenes = new(StringComparer.Ordinal)
    {
        "ping", "shutdown", "localize", "load_save", "new_game", "save_game", "list_saves", "delete_save",
        "setup_options", "hall_of_fame", "credits_data", "mods_list", "mods_apply", "autosave_config", "stock_get",
        "ship_designs", "leaders_list", "map_anomalies", "map_blockers", "colony_preview_rename_system",
        "diplomacy_request_feedback", "diplomacy_request_audience", "assault_open", "endgame_continue", "colonization_ack", "fleet_reach",
    };

    private static readonly string[] AsSufijosLectura =
    {
        "_list", "_overview", "_options", "_preview", "_pending", "_status", "_tooltips", "_targets", "_compare",
        "_completed", "_rankings", "_progress", "_check", "_known", "_slots", "_route", "_voice", "_view",
        "_details", "_summary",
    };

    private static bool AsEsOrden(string method)
    {
        if (AsNoOrdenes.Contains(method) || method.StartsWith("custom_race_", StringComparison.Ordinal)) return false;
        if (method.StartsWith("get_", StringComparison.Ordinal) || method.Contains("_get_", StringComparison.Ordinal)) return false;
        foreach (var s in AsSufijosLectura)
            if (method.EndsWith(s, StringComparison.Ordinal)) return false;
        return true;
    }

    private static void AsBorrarPar(string save)
    {
        if (File.Exists(save)) File.Delete(save);
        if (File.Exists(ColaRuta(save))) File.Delete(ColaRuta(save));
    }

    /// Mueve el par .save + .moomac.json; sin .moomac.json de origen, el del destino se borra (sería de otro save).
    private static void AsMoverPar(string origen, string destino)
    {
        if (!File.Exists(origen)) return;
        if (File.Exists(ColaRuta(origen))) File.Move(ColaRuta(origen), ColaRuta(destino), overwrite: true);
        else if (File.Exists(ColaRuta(destino))) File.Delete(ColaRuta(destino));
        File.Move(origen, destino, overwrite: true);
    }
}
