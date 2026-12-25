using System.Text.Json;

namespace MooServer;

// Despacho de métodos JSON-RPC agregados por cada fase del rediseño.
// Cada fase implementa su gancho en su propio archivo (GameSession.Fase2.cs, GameSession.Fase3.cs)
// y usa Program.GetString/GetInt/GetRequiredInt/GetNullableInt/GetBool para leer parámetros.
public sealed partial class GameSession
{
    private partial bool TryDispatchPartida(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchFase2(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchFase3(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchFlotas(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchMapa(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchCola(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchAvisos(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchCombate(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchPendientes(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchOrdenes(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchConsejo(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchPlaneta(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchGnn(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchVictoria(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchEspionaje(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchLideres(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchDiploIA(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchDisenos(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchInvestigacion(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchVoces(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchFinPartida(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchColonizar(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchBarra(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchMods(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchObjetos(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchAutosave(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchBolsa(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchDiploDetalle(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchColonia(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchDiploMesa(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchRetirada(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchAntaranos(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchHallazgos(string method, JsonElement? p, out object? result);
    private partial bool TryDispatchTactico(string method, JsonElement? p, out object? result);

    public bool TryDispatchExtension(string method, JsonElement? p, out object? result)
    {
        if (TryDispatchPartida(method, p, out result)) return true;   // new_game, save_game y list_saves (GameSession.Partida.cs)
        if (TryDispatchFase2(method, p, out result)) return true;
        if (TryDispatchFase3(method, p, out result)) return true;
        if (TryDispatchFlotas(method, p, out result)) return true;
        if (TryDispatchMapa(method, p, out result)) return true;
        if (TryDispatchCola(method, p, out result)) return true;
        if (TryDispatchAvisos(method, p, out result)) return true;
        if (TryDispatchCombate(method, p, out result)) return true;
        if (TryDispatchPendientes(method, p, out result)) return true;
        if (TryDispatchOrdenes(method, p, out result)) return true;
        if (TryDispatchConsejo(method, p, out result)) return true;
        if (TryDispatchPlaneta(method, p, out result)) return true;
        if (TryDispatchGnn(method, p, out result)) return true;
        if (TryDispatchVictoria(method, p, out result)) return true;
        if (TryDispatchEspionaje(method, p, out result)) return true;
        if (TryDispatchLideres(method, p, out result)) return true;
        if (TryDispatchDiploIA(method, p, out result)) return true;
        if (TryDispatchDisenos(method, p, out result)) return true;
        if (TryDispatchInvestigacion(method, p, out result)) return true;
        if (TryDispatchVoces(method, p, out result)) return true;   // audience_voice (GameSession.Voces.cs)
        if (TryDispatchFinPartida(method, p, out result)) return true;   // endgame_status, endgame_continue (GameSession.FinPartida.cs)
        if (TryDispatchColonizar(method, p, out result)) return true;   // colonization_pending, colonization_ack (GameSession.Colonizar.cs)
        if (TryDispatchBarra(method, p, out result)) return true;   // topbar_tooltips y autoturn_check (GameSession.Barra.cs)
        if (TryDispatchMods(method, p, out result)) return true;   // mods_list y mods_apply (GameSession.Mods.cs)
        if (TryDispatchObjetos(method, p, out result)) return true;   // development_scrap (GameSession.Objetos.cs)
        if (TryDispatchAutosave(method, p, out result)) return true;   // autosave_config (GameSession.Autosave.cs)
        if (TryDispatchBolsa(method, p, out result)) return true;   // stock_get, stock_buy, stock_sell (GameSession.Bolsa.cs)
        if (TryDispatchDiploDetalle(method, p, out result)) return true;   // diplomacy_civ_details, diplomacy_expiring_summary (GameSession.DiploDetalle.cs)
        if (TryDispatchColonia(method, p, out result)) return true;   // colony_tooltips, colony_items_info, colony_templates, colony_move_preview, colony_repeat_item, player_summary (GameSession.Colonia.cs)
        if (TryDispatchDiploMesa(method, p, out result)) return true;   // diplomacy_request_audience, ai_diplomacy_counter (GameSession.DiploMesa.cs)
        if (TryDispatchRetirada(method, p, out result)) return true;   // battle_retreat_answer (GameSession.Retirada.cs)
        if (TryDispatchAntaranos(method, p, out result)) return true;   // antaran_audiences (GameSession.Antaranos.cs)
        if (TryDispatchHallazgos(method, p, out result)) return true;   // discoveries_pending (GameSession.Hallazgos.cs)
        if (TryDispatchTactico(method, p, out result)) return true;   // tactical_* (GameSession.Tactico.cs)
        result = null;
        return false;
    }
}
