using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Text;

namespace MooHeadless.Bridge;

public static class HeadlessUnityBridge
{
    public static string StreamingAssetsPath { get; set; } = string.Empty;
    public static string DataPath { get; set; } = string.Empty;
    public static string PersistentDataPath { get; set; } = string.Empty;
    public static string ExtractedResourcesRoot { get; set; } = string.Empty;

    public static bool VerboseLogs { get; set; } = false;
    public static Action<int, string>? OnLog { get; set; }
    public static Action<Exception>? OnLogException { get; set; }

    /// Autobuild de los mods del port: recibe la colonia y devuelve qué construir, o null para seguir la plantilla de siempre.
    public static Func<object, object?>? AutobuildPicker { get; set; }
    public static object? PickAutobuild(object colony) => AutobuildPicker?.Invoke(colony);

    private static readonly Stopwatch _uptime = Stopwatch.StartNew();
    private static readonly ConcurrentDictionary<string, int> _intPrefs = new();
    private static readonly ConcurrentDictionary<string, float> _floatPrefs = new();
    private static readonly ConcurrentDictionary<string, string> _stringPrefs = new();
    private static readonly ConditionalWeakTable<object, string> _textAssetContent = new();
    private static readonly object _rngLock = new();
    private static Random _rng = new(12345);
    private static int _rngSeed = 12345;

    // Debug (Unity 5.2 Internal_Log levels: 0=Log, 1=Warning, 2=Error)
    public static void InternalLog(int level, string msg, object? obj)
    {
        if (OnLog != null)
        {
            OnLog(level, msg ?? string.Empty);
            return;
        }
        if (VerboseLogs || level >= 2)
        {
            string tag = level switch { 0 => "LOG", 1 => "WRN", 2 => "ERR", _ => $"L{level}" };
            Console.WriteLine($"[Unity:{tag}] {msg}");
        }
    }

    public static void InternalLogException(Exception ex, object? obj)
    {
        if (OnLogException != null)
        {
            OnLogException(ex);
            return;
        }
        Console.WriteLine($"[Unity:EXC] {ex}");
    }

    public static bool GetIsDebugBuild() => false;

    // Application
    public static string GetStreamingAssetsPath() => StreamingAssetsPath;
    public static string GetDataPath() => DataPath;
    public static string GetPersistentDataPath() => PersistentDataPath;
    public static int GetPlatform() => 1; // RuntimePlatform.OSXPlayer = 1
    public static void Quit() { }

    // Time
    public static float GetRealtimeSinceStartup() => (float)_uptime.Elapsed.TotalSeconds;
    public static float GetDeltaTime() => 1f / 60f;
    public static float GetTime() => (float)_uptime.Elapsed.TotalSeconds;

    // PlayerPrefs
    public static bool TrySetInt(string key, int value) { _intPrefs[key] = value; return true; }
    public static bool TrySetFloat(string key, float value) { _floatPrefs[key] = value; return true; }
    public static bool TrySetString(string key, string value) { _stringPrefs[key] = value; return true; }
    public static int GetInt(string key, int defaultValue) => _intPrefs.TryGetValue(key, out var v) ? v : defaultValue;
    public static float GetFloat(string key, float defaultValue) => _floatPrefs.TryGetValue(key, out var v) ? v : defaultValue;
    public static string GetString(string key, string defaultValue) => _stringPrefs.TryGetValue(key, out var v) ? v : defaultValue;
    public static bool HasKey(string key) => _intPrefs.ContainsKey(key) || _floatPrefs.ContainsKey(key) || _stringPrefs.ContainsKey(key);
    public static void DeleteKey(string key) { _intPrefs.TryRemove(key, out _); _floatPrefs.TryRemove(key, out _); _stringPrefs.TryRemove(key, out _); }
    public static void DeleteAll() { _intPrefs.Clear(); _floatPrefs.Clear(); _stringPrefs.Clear(); }
    public static void SavePrefs() { }

    // Random
    public static int GetRandomSeed() => _rngSeed;
    public static void SetRandomSeed(int seed)
    {
        lock (_rngLock)
        {
            _rngSeed = seed;
            _rng = new Random(seed);
        }
    }
    public static float GetRandomValue()
    {
        lock (_rngLock) return (float)_rng.NextDouble();
    }
    public static float RandomRangeFloat(float min, float max)
    {
        lock (_rngLock) return min + (float)_rng.NextDouble() * (max - min);
    }
    public static int RandomRangeInt(int min, int max)
    {
        lock (_rngLock) return min >= max ? min : _rng.Next(min, max);
    }

    // Object & StackTrace
    public static bool CompareBaseObjects(object? lhs, object? rhs) => ReferenceEquals(lhs, rhs);
    public static bool DoesObjectWithInstanceIDExist(int id) => id != 0;
    public static string ExtractStackTrace() => Environment.StackTrace;

    // Resources & TextAsset
    public static object? ResourcesLoad(string path, Type systemTypeInstance)
    {
        if (string.IsNullOrEmpty(path) || string.IsNullOrEmpty(ExtractedResourcesRoot))
            return null;

        if (systemTypeInstance?.FullName == "UnityEngine.TextAsset" || systemTypeInstance?.FullName == "UnityEngine.Object")
        {
            string normalized = path.Replace('\\', '/').TrimStart('/').ToLowerInvariant();
            string[] candidates =
            [
                Path.Combine(ExtractedResourcesRoot, normalized + ".yaml"),
                Path.Combine(ExtractedResourcesRoot, normalized + ".txt"),
                Path.Combine(ExtractedResourcesRoot, normalized)
            ];
            foreach (var file in candidates)
            {
                if (File.Exists(file))
                {
                    string content = File.ReadAllText(file);
                    // Instantiate UnityEngine.TextAsset via Activator (we'll ensure default ctor is public)
                    var taType = systemTypeInstance.FullName == "UnityEngine.TextAsset"
                        ? systemTypeInstance
                        : systemTypeInstance.Assembly.GetType("UnityEngine.TextAsset")!;
                    var instance = RuntimeHelpers.GetUninitializedObject(taType);
                    _textAssetContent.AddOrUpdate(instance, content);
                    return instance;
                }
            }
        }
        return null;
    }

    public static string GetTextAssetText(object instance)
        => _textAssetContent.TryGetValue(instance, out var s) ? s : string.Empty;

    public static byte[] GetTextAssetBytes(object instance)
        => Encoding.UTF8.GetBytes(GetTextAssetText(instance));

    // AssetBundle stub (UCP optional asset bundles — headless doesn't load textures/meshes)
    public static object? CreateAssetBundleFromFile(string path) => null;
    public static string[] GetAllAssetNames(object? bundle) => Array.Empty<string>();

    // Safe Assembly.GetTypes() for ProtoBufModelBuilder (ignores Scaleform UI MonoBehaviours and open generic definitions)
    public static Type[] SafeGetTypes(System.Reflection.Assembly asm)
    {
        Type?[] raw;
        try { raw = asm.GetTypes(); }
        catch (System.Reflection.ReflectionTypeLoadException ex) { raw = ex.Types; }
        return raw.Where(t => t != null && !t.IsGenericTypeDefinition).ToArray()!;
    }
}
