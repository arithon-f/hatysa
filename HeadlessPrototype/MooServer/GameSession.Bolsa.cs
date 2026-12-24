using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Settlements;

namespace MooServer;

// Interstellar Stock Exchange (victoria económica): datos de SWFInvestPopup.FillStockData y las órdenes de
// OnBuyClicked/OnSellClicked (ActionBuyShares/ActionSellShares, que el motor aplica en Civilization.OnAction → Invest).
// La bolsa abre cuando una civilización mayor llega a ser miembro (Universe.CheckForInterstellarStockExchange) y solo si la
// victoria económica está habilitada. No hay tope de acciones: el total es la suma de lo que tiene cada imperio vivo.
// Victoria: GDP propio y acciones propias, ambos ≥ GetSharesToWin(vivos), durante GDP_ACCOMPLISHED_TURNS turnos.

public sealed record StockHolderDto(
    int CivId,
    string Name,
    string RaceKey,
    string RaceAssetFolder,
    string ColorHex,
    string LogoPath,
    bool IsLocal,
    bool IsKnown,
    int Gdp,
    double GdpSharePercent,
    int Shares,
    double SharePercent);

public sealed record StockExchangeDto(
    bool IsActive,
    bool EconomicVictoryEnabled,
    int Turn,
    int GalacticGdp,
    int TotalShares,
    int? AvailableShares,          // null: la bolsa no tiene tope de acciones
    int PlayerShares,
    double PlayerSharePercent,
    int PlayerGdp,
    double PlayerGdpSharePercent,
    double WinThresholdPercent,
    int VictoryHoldTurns,
    int? VictoryTurnsRemaining,    // con ambas metas cumplidas, turnos por terminar para ganar (1 = se gana al terminar este)
    int BuyPrice,
    int SellPrice,
    int PlayerCredits,
    int PlayerIncome,
    int MaxAffordableBuy,
    bool CanBuy,
    bool CanSell,
    string? BlockedReason,
    List<StockHolderDto> Holders);

public sealed record StockActionResultDto(StockExchangeDto Exchange, GalaxySnapshot Snapshot);

public sealed partial class GameSession
{
    private partial bool TryDispatchBolsa(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "stock_get":
                result = BolsaDto(Program.GetBool(p, "revealAll", false));
                return true;
            case "stock_buy":
                result = BolsaOperar(comprar: true, Program.GetRequiredInt(p, "quantity"), Program.GetBool(p, "revealAll", false));
                return true;
            case "stock_sell":
                result = BolsaOperar(comprar: false, Program.GetRequiredInt(p, "quantity"), Program.GetBool(p, "revealAll", false));
                return true;
            default:
                result = null;
                return false;
        }
    }

    private static InterstellarStockExchange? BolsaDe(Universe u, Civilization civ) =>
        u.interstellarStockExchanges != null && u.interstellarStockExchanges.TryGetValue(civ.ID, out var ise) ? ise : null;

    private StockExchangeDto BolsaDto(bool revealAll)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var ise = BolsaDe(u, localCiv);
        bool habilitada = u.IsVictoryConditionEnabled(Universe.VictoryType.Economic);
        bool activa = u.isISEActive && ise != null;

        float geo = u.GetGEOValue();
        float totalShares = u.GetGSMTotalShares();
        int vivos = Math.Max(1, u.LiveMajorCivs.Count());
        double umbral = InterstellarStockExchange.GetSharesToWin(vivos) * 100.0;

        int buy = ise?.GetBuyPrice() ?? 0;
        int sell = ise?.GetSellPrice() ?? 0;
        int creditos = (int)Math.Floor(localCiv.billionCredits);
        int maxCompra = buy > 0 ? Math.Max(0, creditos / buy) : 0;
        int propias = ise?.gmfShares ?? 0;

        string? bloqueo = null;
        if (!habilitada) bloqueo = "Economic Victory is disabled in this game.";
        else if (!activa) bloqueo = "The Interstellar Stock Exchange has not opened yet.";
        else if (!localCiv.IsAlive) bloqueo = "Your empire has been eliminated.";
        else if (_server?.GetState() != ServerState.PlayersStage) bloqueo = "Shares can only be traded during your turn.";
        bool operable = bloqueo == null;

        int? restantes = null;
        if (ise != null && BolsaCuenta(u, localCiv, ise))
            // Turnos que hay que terminar, el actual incluido: CheckEconomicCondition compara antes de turn++, así que coincide
            // con el número del aviso notification_path_to_economic_victory
            restantes = Math.Max(1, InterstellarStockExchange.GDP_ACCOMPLISHED_TURNS - (u.turn - ise.economicVictoryAccomplishedTurn) + 1);

        var holders = new List<StockHolderDto>();
        // Como FillStockData: el jugador primero y luego las demás civilizaciones mayores vivas. El original muestra los
        // colores de todas; aquí las desconocidas van en gris, porque el color delata la raza.
        foreach (var civ in u.LiveMajorCivs.OrderBy(c => c.ID == localCiv.ID ? 0 : 1).ThenBy(c => c.ID))
        {
            var cIse = BolsaDe(u, civ);
            bool local = civ.ID == localCiv.ID;
            bool conocida = revealAll || local || localCiv.HasRelationshipWith(civ);
            string folder = conocida ? ResolveRaceAssetFolder(civ.race) : "UNKNOWN";
            int acciones = cIse?.gmfShares ?? 0;
            holders.Add(new StockHolderDto(
                CivId: civ.ID,
                Name: conocida ? LocalizeOrRaw(civ.Name) : ImperioDesconocido,
                RaceKey: conocida ? (civ.race?.key ?? string.Empty) : "unknown",
                RaceAssetFolder: folder,
                ColorHex: conocida ? RaceColorHex(civ.race) : ColorDesconocido,
                LogoPath: conocida ? (civ.race?.logo ?? $"assets/races/{folder}/logo.png") : "assets/races/UNKNOWN/logo.png",
                IsLocal: local,
                IsKnown: conocida,
                Gdp: (int)Math.Round(cIse?.GetGDP() ?? 0f),
                GdpSharePercent: u.GetGEOPercentage(civ) * 100.0,
                Shares: acciones,
                SharePercent: totalShares > 0f ? acciones / (double)totalShares * 100.0 : 0.0));
        }

        return new StockExchangeDto(
            IsActive: activa,
            EconomicVictoryEnabled: habilitada,
            Turn: u.turn,
            GalacticGdp: (int)Math.Round(geo),
            TotalShares: (int)totalShares,
            AvailableShares: null,
            PlayerShares: propias,
            PlayerSharePercent: u.GetGSMSharesPercentage(localCiv) * 100.0,
            PlayerGdp: (int)Math.Round(ise?.GetGDP() ?? 0f),
            PlayerGdpSharePercent: u.GetGEOPercentage(localCiv) * 100.0,
            WinThresholdPercent: umbral,
            VictoryHoldTurns: InterstellarStockExchange.GDP_ACCOMPLISHED_TURNS,
            VictoryTurnsRemaining: restantes,
            BuyPrice: buy,
            SellPrice: sell,
            PlayerCredits: creditos,
            PlayerIncome: (int)Math.Round(localCiv.CalculateTotalIncome()),
            MaxAffordableBuy: maxCompra,
            CanBuy: operable && maxCompra >= 1,
            CanSell: operable && propias >= 1,
            BlockedReason: bloqueo,
            Holders: holders);
    }

    /// stock_buy / stock_sell { quantity }: mismas validaciones que OnBuyClicked/OnSellClicked y la orden por el servidor.
    private StockActionResultDto BolsaOperar(bool comprar, int cantidad, bool revealAll)
    {
        if (cantidad < 1) throw new ArgumentException("quantity must be at least 1.");
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var antes = BolsaDto(revealAll);
        if (antes.BlockedReason != null) throw new InvalidOperationException(antes.BlockedReason);
        var ise = BolsaDe(u, localCiv) ?? throw new InvalidOperationException("The Interstellar Stock Exchange has not opened yet.");

        GameAction action;
        if (comprar)
        {
            long costo = (long)cantidad * ise.GetBuyPrice();
            if (costo > localCiv.billionCredits)
                throw new InvalidOperationException($"Not enough credits: {cantidad} shares cost {costo} BC and you have {(int)Math.Floor(localCiv.billionCredits)} BC.");
            action = new ActionBuyShares(localCiv, cantidad);
        }
        else
        {
            if (cantidad > ise.gmfShares)
                throw new InvalidOperationException($"Not enough shares: you own {ise.gmfShares}.");
            action = new ActionSellShares(localCiv, cantidad);
        }
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();

        return new StockActionResultDto(BolsaDto(revealAll), GetGalaxySnapshot(revealAll));
    }
}
