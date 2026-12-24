using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;

namespace MooServer;

public sealed record ModEntryDto(
    string Id,
    string Title,
    string Description,
    bool Active,
    int Priority,
    string Folder);

public sealed record ModsListDto(
    List<ModEntryDto> Mods,
    string ConfigPath);

// Gestión de mods locales: lectura de overrides desde mods.json en el arranque (antes de InitializeGameData),
// saneo de listas de razas cargadas por mods, y RPCs mods_list / mods_apply (escritura atómica sin tocar config.cfg).
public sealed partial class GameSession
{
    public static readonly string DefaultModsConfigPath = MooPaths.Support + "/mods.json";

    private static readonly JsonSerializerOptions ModsJsonReadOpts = new()
    {
        PropertyNameCaseInsensitive = true
    };

    private static readonly JsonSerializerOptions ModsJsonWriteOpts = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = true
    };

    private sealed class ModsConfigFile
    {
        public List<ModConfigOverride>? Mods { get; set; }
    }

    private sealed class ModConfigOverride
    {
        public string? Id { get; set; }
        public bool? Active { get; set; }
        public int? Priority { get; set; }
    }

    public List<string> ActiveModFolders =>
        _client.mods
            .Where(m => m.active && !string.IsNullOrEmpty(m.folder))
            .Select(m => m.folder)
            .ToList();

    /// TimelineManager.IsSaveModCompatible: null si el save se hizo con los mismos mods en el mismo orden; si no, una línea por
    /// mod que falta («-») o sobra («+»), o vacío si solo cambia el orden.
    private string? ModsDiferencias(Savegame sg)
    {
        // El original pega al nombre un hash de los archivos del mod (hasta 8 dígitos hexadecimales); aquí el id es solo el nombre
        string Nombre(string id) => _client.mods.Select(m => m.id).Where(m => id.StartsWith(m, StringComparison.Ordinal)
                && System.Text.RegularExpressions.Regex.IsMatch(id[m.Length..], "^[0-9a-f]{0,8}$")).MaxBy(m => m.Length)
            ?? System.Text.RegularExpressions.Regex.Replace(id, "[0-9a-f]{6,8}$", "");
        var suyos = (sg.mods ?? new()).Select(Nombre).ToList();
        var activos = _client.GetActiveModIDs();
        if (suyos.SequenceEqual(activos)) return null;
        return string.Join("\n", suyos.Except(activos).Select(m => "-" + m).Concat(activos.Except(suyos).Select(m => "+" + m)));
    }

    private static string ModsConfigPath()
    {
        string? env = Environment.GetEnvironmentVariable("MOO_MODS_CONFIG_FILE");
        return !string.IsNullOrWhiteSpace(env) ? env : DefaultModsConfigPath;
    }

    private static List<ModConfigOverride>? ReadModOverrides(string configPath)
    {
        if (!File.Exists(configPath)) return null;
        try
        {
            string json = File.ReadAllText(configPath);
            var parsed = JsonSerializer.Deserialize<ModsConfigFile>(json, ModsJsonReadOpts);
            return parsed?.Mods;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MooServer:Mods] Could not read overrides from '{configPath}': {ex.Message}");
            return null;
        }
    }

    /// Llamado al final de BootstrapHeadlessClient() antes de Universe.InitializeGameData().
    private static void ApplyModOverrides(List<ModItem> mods)
    {
        string configPath = ModsConfigPath();
        var overrides = ReadModOverrides(configPath);
        if (overrides != null && overrides.Count > 0)
        {
            var byId = new Dictionary<string, ModConfigOverride>(StringComparer.OrdinalIgnoreCase);
            foreach (var ov in overrides)
            {
                if (!string.IsNullOrWhiteSpace(ov.Id))
                    byId[ov.Id] = ov;
            }
            foreach (var m in mods)
            {
                if (string.IsNullOrEmpty(m.id)) continue;
                if (byId.TryGetValue(m.id, out var ov))
                {
                    if (ov.Active.HasValue) m.active = ov.Active.Value;
                    if (ov.Priority.HasValue) m.priority = ov.Priority.Value;
                }
            }
        }
        mods.Sort((a, b) =>
        {
            int cmp = a.priority.CompareTo(b.priority);
            return cmp != 0 ? cmp : StringComparer.OrdinalIgnoreCase.Compare(a.title, b.title);
        });
    }

    /// Llamado en GameSession() justo después de Universe.InitializeGameData() para limpiar entradas nulas en razas de mods.
    private static void SanitizeModdedRaces()
    {
        foreach (RaceType r in SerializedData<RaceType>.ToArray())
        {
            if (r == null) continue;
            r.availableBlueprintTemplates?.RemoveAll(t => t == null);
            r.preferredTechApps?.RemoveAll(t => t == null);
        }
    }

    private static string ReadModDescription(string? folder)
    {
        if (string.IsNullOrWhiteSpace(folder)) return string.Empty;
        string path = Path.Combine(folder, "description.txt");
        if (!File.Exists(path)) return string.Empty;
        try
        {
            return File.ReadAllText(path)
                .Replace("\r\n", "\n")
                .Replace('\r', '\n')
                .Trim();
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MooServer:Mods] Could not read description '{path}': {ex.Message}");
            return string.Empty;
        }
    }

    private partial bool TryDispatchMods(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "mods_list":
                result = ModsList();
                return true;

            case "mods_apply":
                result = ModsApply(p);
                return true;

            default:
                result = null;
                return false;
        }
    }

    private ModsListDto ModsList()
    {
        string configPath = ModsConfigPath();
        var overrides = ReadModOverrides(configPath);
        var byId = new Dictionary<string, ModConfigOverride>(StringComparer.OrdinalIgnoreCase);
        if (overrides != null)
        {
            foreach (var ov in overrides)
            {
                if (!string.IsNullOrWhiteSpace(ov.Id))
                    byId[ov.Id] = ov;
            }
        }

        var entries = new List<ModEntryDto>(_client.mods.Count);
        foreach (var m in _client.mods)
        {
            string id = m.id ?? m.title ?? string.Empty;
            bool active = m.active;
            int priority = m.priority;
            if (!string.IsNullOrEmpty(id) && byId.TryGetValue(id, out var ov))
            {
                if (ov.Active.HasValue) active = ov.Active.Value;
                if (ov.Priority.HasValue) priority = ov.Priority.Value;
            }
            entries.Add(new ModEntryDto(
                Id: id,
                Title: m.title ?? id,
                Description: ReadModDescription(m.folder),
                Active: active,
                Priority: priority,
                Folder: m.folder ?? string.Empty));
        }

        entries.Sort((a, b) =>
        {
            int cmp = a.Priority.CompareTo(b.Priority);
            return cmp != 0 ? cmp : StringComparer.OrdinalIgnoreCase.Compare(a.Title, b.Title);
        });

        return new ModsListDto(entries, configPath);
    }

    private object ModsApply(JsonElement? p)
    {
        if (!p.HasValue || p.Value.ValueKind != JsonValueKind.Object
            || !p.Value.TryGetProperty("mods", out var modsEl)
            || modsEl.ValueKind != JsonValueKind.Array)
        {
            throw new ArgumentException("Parameter 'mods' array is required.");
        }

        var incoming = new List<(string Id, bool Active, int? Priority)>();
        var incomingById = new Dictionary<string, (bool Active, int? Priority, int Index)>(StringComparer.OrdinalIgnoreCase);
        int idx = 0;
        foreach (var item in modsEl.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.Object)
                throw new ArgumentException("Each entry in 'mods' must be an object.");
            string? id = item.TryGetProperty("id", out var idEl) && idEl.ValueKind == JsonValueKind.String
                ? idEl.GetString()
                : null;
            if (string.IsNullOrWhiteSpace(id))
                throw new ArgumentException("Each mod entry must specify a non-empty string 'id'.");
            if (!item.TryGetProperty("active", out var actEl)
                || (actEl.ValueKind != JsonValueKind.True && actEl.ValueKind != JsonValueKind.False))
            {
                throw new ArgumentException($"Mod '{id}' must specify a boolean 'active' field.");
            }
            int? priority = item.TryGetProperty("priority", out var prioEl) && prioEl.TryGetInt32(out var prioVal)
                ? prioVal
                : null;
            incoming.Add((id, actEl.GetBoolean(), priority));
            incomingById[id] = (actEl.GetBoolean(), priority, idx);
            idx++;
        }

        string configPath = ModsConfigPath();
        var current = ModsList().Mods;
        var merged = new List<ModConfigOverride>(current.Count);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        foreach (var m in current)
        {
            bool active = m.Active;
            int priority = m.Priority;
            if (incomingById.TryGetValue(m.Id, out var upd))
            {
                active = upd.Active;
                priority = upd.Priority ?? (priority == int.MaxValue ? upd.Index : priority);
            }
            merged.Add(new ModConfigOverride { Id = m.Id, Active = active, Priority = priority });
            seen.Add(m.Id);
        }

        foreach (var entry in incoming)
        {
            if (seen.Contains(entry.Id)) continue;
            Console.Error.WriteLine($"[MooServer:Mods] Unknown mod id in mods_apply (preserved in config): {entry.Id}");
            merged.Add(new ModConfigOverride
            {
                Id = entry.Id,
                Active = entry.Active,
                Priority = entry.Priority ?? int.MaxValue
            });
            seen.Add(entry.Id);
        }

        merged.Sort((a, b) =>
        {
            int cmp = (a.Priority ?? int.MaxValue).CompareTo(b.Priority ?? int.MaxValue);
            return cmp != 0 ? cmp : StringComparer.OrdinalIgnoreCase.Compare(a.Id, b.Id);
        });

        string? dir = Path.GetDirectoryName(configPath);
        if (!string.IsNullOrEmpty(dir))
            Directory.CreateDirectory(dir);

        string payload = JsonSerializer.Serialize(new ModsConfigFile { Mods = merged }, ModsJsonWriteOpts);
        string tmpPath = $"{configPath}.{Environment.ProcessId}.{Guid.NewGuid():N}.tmp";
        try
        {
            File.WriteAllText(tmpPath, payload);
            File.Move(tmpPath, configPath, overwrite: true);
        }
        finally
        {
            if (File.Exists(tmpPath))
            {
                try { File.Delete(tmpPath); } catch { }
            }
        }

        var knownIds = _client.mods
            .Select(m => m.id ?? m.title ?? string.Empty)
            .Where(s => !string.IsNullOrEmpty(s))
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        int activeCount = merged.Count(m => m.Active == true && !string.IsNullOrEmpty(m.Id) && knownIds.Contains(m.Id));
        return new
        {
            ok = true,
            activeCount,
            requiresReload = true
        };
    }
}
