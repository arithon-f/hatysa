using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Espionage;
using Backend.Notifications;
using Backend.Settlements;

namespace MooServer;

/// Decisión obligatoria del turno: una notificación MustResolve todavía válida (StageGalaxyView.HasBlockingNotifications).
/// Kind/ButtonType = modo de la barra NEXT TURN del SWF (EndTurnButton._dataMap); Label ya viene localizado en mayúsculas.
/// Button = false para las que el original no pone en la barra (naves mejoradas: «continue» en RefreshNotifications).
public sealed record PendienteDto(
    int Id,
    string Kind,
    string Label,
    string Title,
    string Description,
    int PriorityNumber,
    bool Button,
    int? ColonyId,
    int? PlanetId,
    int? StarId,
    int? SpyId,
    string? TechKey);

/// Resultado de turn_end: con decisiones pendientes el turno no avanza (Blocked) y Result queda nulo.
public sealed record TurnEndDto(bool Blocked, List<PendienteDto> Pending, EndTurnResult? Result);

// Decisiones obligatorias del turno (MustResolve) y fin de turno que las respeta, como HerefordGame.CanPassTurn.
public sealed partial class GameSession
{
    // Resultado que abrió la pausa actual del turno (elección del Consejo, propuesta de la IA o ataque)
    private (Universe U, EndTurnResult Res)? _pausa;

    // Lo único que se admite mientras el turno está en pausa: lecturas, las respuestas de la pausa y el fin de turno
    // (que devuelve la pausa o la resuelve). Las órdenes alterarían el turno suspendido y sus acumuladores.
    private static readonly HashSet<string> _metodosEnPausa = new()
    {
        "ping", "list_saves", "load_save", "new_game", "shutdown",
        "setup_options", "custom_race_validate", "custom_race_list", "custom_race_save", "custom_race_delete", "delete_save",
        "end_turn", "turn_end", "turn_pending", "council_vote", "ai_diplomacy_respond", "ai_diplomacy_counter", "ai_diplomacy_pending", "battle_retreat_answer",
        "notification_dismiss", "notification_dismiss_all",   // solo ocultan avisos de la columna
        "get_galaxy_snapshot", "get_star_detail", "get_colony_detail", "get_tech_tree", "colony_get_view",
        "colony_preview_rename_system", "fleets_get_list", "planets_get_known", "planet_view", "diplomacy_get_overview",
        "diplomacy_get_audience", "diplomacy_request_feedback", "diplomacy_civ_details", "empire_get_overview", "research_get_overview",
        "research_completed", "gnn_rankings", "fleet_preview_route", "localize", "fleet_build_options",
        "fleet_upgrade_options", "fleet_scrap_options", "map_anomalies", "victory_progress", "combat_targets",
        "combat_compare", "espionage_overview", "leaders_list", "leader_assign_targets", "ship_designs",
        "ship_design_options", "ship_design_preview",
        "endgame_status", "fleet_orbit_slots", "map_blockers",   // lecturas que el contrato permite siempre (la app pide los lugares orbitales durante las pausas)
        "colonization_pending", "colonization_ack",   // cola de la cinemática de colonización (GameSession.Colonizar.cs): no tocan el universo, solo una lista de la interfaz; también pasan con el popup de fin de partida
        "colony_tooltips", "colony_items_info", "colony_templates", "colony_move_preview", "player_summary", "diplomacy_request_audience",   // lecturas de pantallas que ya pasan
        "topbar_tooltips", "autoturn_check",   // lecturas de la barra superior y del turno automático (GameSession.Barra.cs)
        "audience_voice",   // voz de la frase ya dicha (GameSession.Voces.cs): la audiencia de la IA la pide durante la pausa
        "assault_open",   // qué ofrecer tras una batalla ganada (GameSession.Asalto.cs); la orden espera a que siga el turno
        "tactical_config", "tactical_check", "tactical_start", "tactical_auto", "tactical_finish",   // dirigir el ataque que tiene el turno en pausa, o repetir su cierre (GameSession.Tactico.cs)
        "discoveries_pending",   // pantallas por abrir (GameSession.Hallazgos.cs): solo vacía una lista de la interfaz
        "autosave_config", "hall_of_fame", "credits_data",   // opciones y menú principal: no tocan el universo activo
        "mods_list", "mods_apply"   // gestión de mods (GameSession.Mods.cs): no tocan el universo activo
    };

    /// Program.Dispatch lo llama antes de cada método: fuera de PlayersStage solo pasa lo de _metodosEnPausa.
    public void ExigirTurnoAbierto(string method)
    {
        FinPartidaExigir(method);   // con el popup de victoria o derrota abierto no se dan órdenes (GameSession.FinPartida.cs)
        TacticoExigir(method);   // con una batalla abierta, solo lecturas y tactical_* (GameSession.Tactico.cs)
        if (_server == null || _universe == null || TacticoEnCurso || _metodosEnPausa.Contains(method)) return;
        if (_server.GetState() != ServerState.PlayersStage)
        {
            if (!ConsejoPendiente(_universe, _server) && !DiploIAPendiente(_universe) && !RetiradaPendiente(_universe))
                throw new RpcCodeException(TurnoSinTerminar(_server));   // el turno falló a medias (GameSession.Fallos.cs)
            throw new InvalidOperationException("A vote, proposal or attack is pending: answer it before giving orders.");
        }
    }

    private void PausaGuardar(Universe u, EndTurnResult res) => _pausa = (u, res);

    /// La pausa en curso, tal como la devolvió el fin de turno que la abrió; null si el turno no está en pausa.
    private EndTurnResult? PausaActual(Universe u)
    {
        var server = RequireServer();
        bool consejo = ConsejoPendiente(u, server);
        if (!consejo && !DiploIAPendiente(u) && !RetiradaPendiente(u)) { _pausa = null; return null; }   // terminó: no retener el turno ni su universo
        if (_pausa is { } x && ReferenceEquals(x.U, u) && x.Res.Turn == u.turn) return x.Res;
        // Sin el resultado guardado (no debería pasar): solo la elección o la propuesta
        var snap = GetGalaxySnapshot(false);
        return new EndTurnResult(u.turn, u.CurrentYear, 0, new List<CombatReportDto>(), snap.Notifications, snap,
            Council: consejo ? BuildCouncilElectionDto(u, u.galacticCouncil!, RequireLocalCiv()) : null,
            AiDiplomacy: !consejo && DiploIAPendiente(u) ? new List<AiDiplomacyDto> { _diploPendiente!.Value.Dto } : null,
            Retreat: RetiradaPendiente(u) ? _retirada!.Value.Dto : null);
    }

    private partial bool TryDispatchPendientes(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "turn_pending":
                result = MpPendientes(RequireLocalCiv());
                return true;

            case "turn_end":
            {
                // En pausa (Consejo o propuesta de la IA) se devuelve la misma pausa: no se mira MustResolve, no se
                // rechaza la propuesta ni se vota por respaldo (eso queda para end_turn, el fin de turno forzado)
                if (PausaActual(RequireUniverse()) is { } pausa)
                {
                    result = new TurnEndDto(false, new List<PendienteDto>(), pausa);
                    return true;
                }
                var pend = MpPendientes(RequireLocalCiv());
                result = pend.Count > 0
                    ? new TurnEndDto(true, pend, null)
                    : new TurnEndDto(false, pend, EndTurn(Program.GetBool(p, "revealAll", false)));
                return true;
            }

            case "pending_resolve":
                result = MpResolverPendiente(Program.GetRequiredInt(p, "id"));
                return true;

            default:
                result = null;
                return false;
        }
    }

    /// Lista de decisiones bloqueantes del jugador local, en el orden de la barra (priorityNumber).
    private List<PendienteDto> MpPendientes(MajorCivilization civ)
    {
        var u = RequireUniverse();
        MpSembrarPendientes(civ);
        var list = new List<PendienteDto>();
        foreach (var n in (civ.notifications ?? new()).Where(n => n != null && n.priority == Notification.Priority.MustResolve).OrderBy(n => n.priorityNumber))
        {
            bool valid;
            try { valid = n.IsStillValid(); } catch { valid = false; }
            if (!valid) continue;
            // Desguace descartado desde la columna (notification_dismiss): el original lo saca de la lista de la etapa
            if (n is NotificationItemScrapped && !n.show) continue;

            string desc = string.Empty;
            try { desc = LocalizeOrRaw(n.GetDescription() ?? string.Empty); } catch { }
            string title = LocalizeOrRaw(n.title ?? string.Empty);
            int? colonyId = null, planetId = null, starId = null, spyId = null;
            string? techKey = null;
            string kind;
            bool button = true;
            switch (n)
            {
                case NotificationResearchRequired:
                    kind = "research";
                    var cur = civ.research.CurrentResearch;
                    // Investigación terminada con rama sin elegir: la barra lleva a elegir la rama de esa tecnología
                    if (cur != null) techKey = cur.key;
                    break;
                case NotificationColonyIsIdle ci:
                    kind = "build";
                    colonyId = ci.colonyID;
                    if (u.GetObject(ci.colonyID) is Colony col)
                    {
                        planetId = col.ColonizedPlanet?.ID;
                        starId = col.ColonizedPlanet?.homeStar?.ID;
                    }
                    break;
                case NotificationSpyIdle si:
                    kind = si.IsNewAgent ? "new_agent" : "espionage";
                    spyId = si.agentID;
                    break;
                case NotificationItemScrapped:
                    kind = "upgrade";
                    break;
                case NotificationShipsUpgraded:
                    kind = "ship_upgrade";
                    button = false;
                    break;
                default:
                    kind = "other";
                    button = false;
                    break;
            }
            // El backend puede dejar dos ResearchRequired (inicio de turno y ResearchComponent): una sola decisión
            if (kind == "research" && list.Any(x => x.Kind == "research")) continue;
            if (string.IsNullOrEmpty(desc)) desc = title;
            list.Add(new PendienteDto(n.id, kind, MpEtiquetaBarra(kind), title, desc, n.priorityNumber, button,
                colonyId, planetId, starId, spyId, techKey));
        }
        return list;
    }

    /// Como Client.Start y el inicio de turno (MajorCivilization): sin investigación elegida o con una colonia
    /// sin producción el original agrega ResearchRequired / ColonyIsIdle. Al cargar una partida aquí no corre
    /// Client.Start, así que se agregan si faltan.
    private static void MpSembrarPendientes(MajorCivilization civ)
    {
        var notifs = civ.notifications ?? new();
        if (civ.research.CurrentResearch == null && !notifs.OfType<NotificationResearchRequired>().Any())
            civ.AppendNotification(new NotificationResearchRequired(civ));
        foreach (var colony in civ.colonies.ToList())
        {
            bool idle = (!colony.Autobuild && colony.GetQueueLength() == 0)
                || (colony.Autobuild && colony.buildKey != 0 && colony.GetBuildableFromAutoBuildQueue() == null);
            if (idle && !(civ.notifications ?? new()).OfType<NotificationColonyIsIdle>().Any(c => c.colonyID == colony.ID))
                civ.AppendNotification(new NotificationColonyIsIdle(colony));
        }
    }

    /// Textos de EndTurnButton._dataMap (claves «UPPER:FE_…» del SWF).
    private static string MpEtiquetaBarra(string kind)
    {
        string key = kind switch
        {
            "research" => "FE_CHOOSE_RESEARCH",
            "build" => "FE_CHOOSE_PRODUCTION",
            "espionage" => "FE_SPY_READY_FOR_ASSIGNMENT",
            "new_agent" => "FE_NEW_SPY_READY",
            "upgrade" => "FE_CLEAR_NOTIFICATIONS",
            "ship_upgrade" => "FE_UPGRADE_YOUR_SHIPS",
            _ => "FE_CONTROLS_PASS_TURN"
        };
        return LocalizeOrRaw(key).ToUpperInvariant();
    }

    /// Resuelve las decisiones que solo hay que ver: desguace y naves mejoradas se quitan como NotificationClick
    /// (removeOnClick). Investigación, producción y espías no se resuelven aquí: se resuelven eligiendo investigación,
    /// producción o una misión en la pantalla de Espionaje (NotificationSpyIdle sigue válida mientras el espía espere).
    private List<PendienteDto> MpResolverPendiente(int id)
    {
        var civ = RequireLocalCiv();
        var n = civ.notifications?.FirstOrDefault(x => x != null && x.id == id);
        if (n is NotificationItemScrapped or NotificationShipsUpgraded)
            civ.notifications!.Remove(n);
        else if (n is NotificationSpyIdle)
            throw new InvalidOperationException("That spy is waiting for orders: assign it from the Espionage screen.");
        return MpPendientes(civ);
    }
}
