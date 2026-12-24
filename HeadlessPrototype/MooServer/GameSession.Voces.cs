using System.Text.Json;
using Backend.Civilizations;
using MooHeadless.Bridge;
using Backend.Diplomacy;

namespace MooServer;

// MARK: - Voces de la audiencia diplomática
// Cada frase del líder sale de AudienceEvent (evento + tipo): ese mismo tipo trae la voz (soundFile) y el estado del
// Animator que la actúa (animatorState), como AudienceCharacterController.CreateAudienceEventFrontend. Los que eligen el
// texto (F3GenerateAudienceDialog, DiploIATexto) registran aquí la voz de cada frase; la app la pide con el texto que
// muestra (audience_voice), sin que los DTO de la audiencia cambien.
public sealed partial class GameSession
{
    /// Voz de la frase: clip en el índice de audio de la app (emperors/<raza>/<carpeta>/<nombre>, en minúsculas),
    /// estado del Animator (clip de habla) y retardo de la voz en segundos (<Raza>AudienceAudioSync.csv, cuadros a 30 fps).
    public sealed record AudienceVoiceDto(string Clip, string State, double Delay, string EventKey, string TypeKey);

    private static readonly object _vocesLock = new();
    private static readonly Dictionary<string, AudienceVoiceDto> _vozPorTexto = new();
    private static readonly Dictionary<string, Dictionary<string, int>> _retardos = new();

    /// Registra la voz de una frase ya elegida. No falla nunca: sin voz, la audiencia sigue muda como antes.
    internal static void RegistrarVozAudiencia(string text, Civilization speaker, string evKey, string typeStr)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        try
        {
            var ae = SerializedData<AudienceEvent>.Get(evKey.ToLowerInvariant());
            var byType = ae?.GetByType(typeStr);
            if (byType == null || string.IsNullOrEmpty(byType.soundFile)) return;
            string race = ResolveVoiceAssetFolder(speaker.race);
            string clip = $"emperors/{race}/{byType.soundFile}".ToLowerInvariant();
            var voz = new AudienceVoiceDto(clip, byType.animatorState ?? "", RetardoVoz(race, byType.soundFile), evKey, typeStr);
            lock (_vocesLock)
            {
                if (_vozPorTexto.Count > 500) _vozPorTexto.Clear();
                _vozPorTexto[text.Trim()] = voz;
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[voces] {evKey}/{typeStr}: {ex.Message}");
        }
    }

    /// Cuadros de espera antes de la voz, como CreateAudienceEventFrontend: clave «RAZA/<nombre sin la carpeta>».
    private static double RetardoVoz(string race, string soundFile)
    {
        Dictionary<string, int>? tabla;
        lock (_vocesLock)
        {
            if (!_retardos.TryGetValue(race, out tabla))
            {
                tabla = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                try
                {
                    string ruta = Path.Combine(HeadlessUnityBridge.StreamingAssetsPath, "LinkTables",
                        char.ToUpperInvariant(race[0]) + race.Substring(1).ToLowerInvariant() + "AudienceAudioSync.csv");
                    foreach (var linea in File.ReadLines(ruta))
                    {
                        int c = linea.LastIndexOf(',');
                        if (c > 0 && int.TryParse(linea[(c + 1)..].Trim(), out int f)) tabla[linea[..c].Trim()] = f;
                    }
                }
                catch { }
                _retardos[race] = tabla;
            }
        }
        int slash = soundFile.IndexOf('/');
        string nombre = slash > 0 ? soundFile[(slash + 1)..] : soundFile;
        // La tabla trae adelantos (−1 cuadro en Gnolam 14): una espera de audio nunca es negativa, un adelanto cuenta como cero.
        return tabla.TryGetValue($"{race}/{nombre}", out int cuadros) ? Math.Max(0, cuadros) / 30.0 : 0;
    }

    private partial bool TryDispatchVoces(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "audience_voice":
            {
                string text = (Program.GetString(p, "text") ?? "").Trim();
                AudienceVoiceDto? voz;
                lock (_vocesLock) _vozPorTexto.TryGetValue(text, out voz);
                result = voz;
                return true;
            }
            case "audience_goodbye":
            {
                // GOODBYE en la audiencia: el líder se despide (AUDIENCE_END_SESSION con el tipo de su tono) antes de cerrar,
                // como StageAudienceView.OnGoodByeButton con la IA. Sin frase para ese tono, text queda vacío.
                int civId = Program.GetRequiredInt(p, "targetCivId");
                var localCiv = RequireLocalCiv();
                var target = RequireUniverse().GetCivilizationByID(civId) as MajorCivilization
                    ?? throw new ArgumentException($"Major civilization {civId} not found.");
                string tone = localCiv.GetRelationshipWith(target).GetInverseRelationship().GetDiplomaticTone().ToString();
                string text = F3GenerateAudienceDialog(target, localCiv, AudienceEvent.EventKey.AUDIENCE_END_SESSION, tone);
                AudienceVoiceDto? voz;
                lock (_vocesLock) _vozPorTexto.TryGetValue(text.Trim(), out voz);
                result = new { text = voz != null ? text : "", voice = voz };
                return true;
            }
            default:
                result = null;
                return false;
        }
    }
}
