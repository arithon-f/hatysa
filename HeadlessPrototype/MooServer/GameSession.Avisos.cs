using System.Text.Json;
using Backend.Notifications;

namespace MooServer;

// Avisos de la columna lateral: mejora propia (el original solo descarta de a uno).
public sealed partial class GameSession
{
    private partial bool TryDispatchAvisos(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "notification_dismiss_all":
            {
                var civ = RequireLocalCiv();
                // Los MustResolve bloquean el fin de turno (HasBlockingNotifications): se resuelven, no se descartan
                foreach (var n in civ.notifications ?? new())
                    if (n != null && n.show && n.priority != Notification.Priority.MustResolve) n.show = false;
                result = BuildNotifications(civ);
                return true;
            }
            default:
                result = null;
                return false;
        }
    }
}
