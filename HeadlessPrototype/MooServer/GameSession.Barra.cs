using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Notifications;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Leaders;
using Backend.Research;
using Backend.Settlements;

namespace MooServer;

/// Línea de un tooltip de la barra superior: texto a la izquierda, centro y derecha (TooltipData.PushLine/PushFullLine),
/// con su nivel de sangría (PushTab/PopTab). Una línea vacía de las tres es un salto; Separator dibuja la línea fina.
public sealed record BarraLineaDto(int Indent, List<MpRunDto> Left, List<MpRunDto> Center, List<MpRunDto> Right, bool Separator = false);

/// Resultado de autoturn_check: Stop = algo exige atención y el turno automático debe detenerse.
public sealed record AutoTurnCheckDto(bool Stop, string? Reason);

// Tooltips de la barra superior del original (TooltipGenerator: ID_EMPIRE_ECONOMY, ID_EMPIRE_COMMAND_POINTS,
// ID_EMPIRE_SECURITY, ID_EMPIRE_RESEARCH, ID_EMPIRE_RESOURCES) y la condición de parada del turno automático
// (HerefordGame.CheckTurnSkipping + StageGalaxyView.stopAutoTurnDueToNotification). Solo lecturas.
public sealed partial class GameSession
{
    // Avisos que no detienen el turno automático (valor por defecto de «AutoTurnIgnore» del original)
    private const string AutoTurnIgnorados = "NotificationAnomalyDetected NotificationColonyGrowth NotificationDevelopmentProductionFinished NotificationNewShipsAvailable NotificationProductionFinished NotificationSpaceMonsterDetected NotificationSpyArrived NotificationThreateningFleetDetected NotificationStarDiscovered";

    private partial bool TryDispatchBarra(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "topbar_tooltips":
            {
                var civ = RequireLocalCiv();
                result = new Dictionary<string, List<BarraLineaDto>>
                {
                    ["economy"] = BarraEconomia(civ),
                    ["commandPoints"] = BarraPuntosMando(civ),
                    ["security"] = BarraSeguridad(civ),
                    ["research"] = BarraInvestigacion(civ),
                    ["resources"] = BarraRecursos(civ),
                };
                return true;
            }
            case "autoturn_check":
            {
                var civ = RequireLocalCiv();
                // La clase base es de los avisos que arma este servidor: detienen los de guerra y espías, no los de mejoras ni hallazgos
                var culpable = (civ.notifications ?? new()).FirstOrDefault(n => n != null && n.show && (n.GetType() == typeof(Notification)
                    ? n.topic is Notification.Topic.Diplomacy or Notification.Topic.Espionage : !AutoTurnIgnorados.Contains(n.GetType().Name)));
                result = AntDetiene(civ.universe) ? new AutoTurnCheckDto(true, "AntaranRaid") : new AutoTurnCheckDto(culpable != null, culpable?.GetType().Name);
                return true;
            }
            default:
                result = null;
                return false;
        }
    }

    /// Equivale a TooltipData: acumula líneas con su sangría.
    private sealed class BarraTip
    {
        public readonly List<BarraLineaDto> Lines = new();
        private int _tab;
        private static List<MpRunDto> R(string? s) => MpRich(s);
        public void Push(string left, string right = "") => Lines.Add(new BarraLineaDto(_tab, R(left), R(""), R(right)));
        public void Full(string left, string center, string right) => Lines.Add(new BarraLineaDto(_tab, R(left), R(center), R(right)));
        public void Empty() => Lines.Add(new BarraLineaDto(_tab, R(""), R(""), R("")));
        public void Separator() => Lines.Add(new BarraLineaDto(_tab, R(""), R(""), R(""), true));
        public void Tab() => _tab++;
        public void Untab() => _tab = Math.Max(0, _tab - 1);
    }

    private static string BarLoc(string key) => StringEnrichment.Get().GetLoc(key);
    private static string BarColor(string s, StringEnrichment.ColorKey c) => StringEnrichment.Get().StrColor(s, c);

    // TooltipGenerator.GetTooltipEmpireEconomy (créditos)
    private static List<BarraLineaDto> BarraEconomia(MajorCivilization civ)
    {
        var t = new BarraTip();
        t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_LINE_1"));
        t.Empty();
        t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_LINE_2"));
        t.Empty();
        t.Empty();
        t.Push(BarLoc("TOOLTIP_COLONIES"));
        t.Tab();
        float perk = civ.CalculateIncomeFromPerk();
        float taxes = civ.CalculateIncomeFromTaxes() - perk;
        float structures = civ.CalculateIncomeFromStructures();
        float tradeGoods = civ.CalculateIncomeFromTradeGoods();
        float resources = civ.CalculateIncomeFromResources() + civ.CalculateIncomeFromResourcesFromLeaderBonus();
        float indep = civ.CalculateIncomeFromIndependentAllies();
        float ours = civ.CalculateIncomeFromOurColonies() + civ.CalculateIncomeFromDevelopments();
        float exchange = ours * civ.GetCurrencyExchangeModifier();
        float leader = ours * (civ.GetGeneralLeaderBonusValue(LeaderBonus.TYPE_CREDITS, 0f) / 100f);
        float blockades = civ.CalculateIncomeFromBlockades();
        float upkeepCol = civ.CalculateColonyUpKeep() + civ.CalculateColonyLogisticsCost();
        float lossBlockade = -civ.CalculateLossByBlockade();
        float subColonies = taxes + upkeepCol + structures + exchange + leader + blockades + tradeGoods + resources + perk + indep + lossBlockade;
        string F(float v) => v.ToString("0.##");
        t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_TAXES"), F(taxes));
        if (structures != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_STRUCTURES"), F(structures));
        if (tradeGoods != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_TRADE_GOODS"), F(tradeGoods));
        if (resources != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_RESOURCES"), F(resources));
        if (indep != 0f) t.Push(BarLoc("FE_INDEPENDENT_PLANETS_TITLE"), F(indep));
        if (civ.HasBuiltStructure("structure_galactic_currency_exchange")) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_CURRENCY_EXCHANGE"), F(exchange));
        if (civ.HasGeneralLeaderBonus(LeaderBonus.TYPE_CREDITS)) t.Push(BarLoc("GENERAL_STRING_LEADER_BONUS"), F(leader));
        if (perk != 0f) t.Push(BarLoc("POLLUTION_REDUCTION_PERK"), F(perk));
        if (blockades > 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_BLOCKADES"), F(blockades));
        if (lossBlockade != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_LOSS_BLOCKADE"), BarColor(F(lossBlockade), StringEnrichment.ColorKey.NONE));
        t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_STRUCTURES_UPKEEP"),
            BarColor(F(upkeepCol - civ.CalculateColonyUnAssimilatedCitizenCost()), StringEnrichment.ColorKey.NONE));
        if (civ.CalculateColonyUnAssimilatedCitizenCost() != 0f)
            t.Push(BarLoc("TOOLTIP_COLONY_MIXED_RACE_MORALE"), BarColor(F(civ.CalculateColonyUnAssimilatedCitizenCost()), StringEnrichment.ColorKey.NONE));
        t.Push(BarColor(BarLoc("TOOLTIP_EMPIRE_ECONOMY_SUBTOTAL_COLONIES"), StringEnrichment.ColorKey.CREDITS),
            BarColor(F(subColonies), subColonies < 0f ? StringEnrichment.ColorKey.NEGATIVE : StringEnrichment.ColorKey.CREDITS));
        t.Untab();
        t.Empty();

        float dealsTotal = TopBarInternalFloat(civ.diplomacy, "GetCreditsIncome") + TopBarInternalFloat(civ.diplomacy, "GetCreditsUpkeep");
        float treaties = TopBarInternalFloat(civ.diplomacy, "GetTradeTreatyIncome");
        float inPay = TopBarInternalFloat(civ.diplomacy, "GetLongTermPaymentIncome");
        float outPay = TopBarInternalFloat(civ.diplomacy, "GetLongTermPaymentUpkeep");
        t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_DIPLOMATIC_DEALS"));
        t.Tab();
        if (treaties != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_TRADE_TREATIES"), BarColor(F(treaties), StringEnrichment.ColorKey.NONE));
        if (inPay != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_INCOMING_PAYMENTS"), BarColor(F(inPay), StringEnrichment.ColorKey.NONE));
        if (outPay != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_OUTGOING_PAYMENTS"), BarColor(F(outPay), StringEnrichment.ColorKey.NONE));
        t.Push(BarColor(BarLoc("TOOLTIP_EMPIRE_ECONOMY_SUBTOTAL_DIPLOMATIC_DEALS"), StringEnrichment.ColorKey.CREDITS),
            BarColor(F(dealsTotal), dealsTotal < 0f ? StringEnrichment.ColorKey.NEGATIVE : StringEnrichment.ColorKey.CREDITS));
        t.Untab();
        t.Empty();

        float devs = civ.CalculateNodeDevelopmentUpKeep() + civ.CalculateStarbaseLogisticsCost();
        float devIncome = 0f;
        t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_DEVELOPMENT_OTHERS"));
        t.Tab();
        foreach (var d in civ.developments)
            foreach (var s in d.structures)
                if (s.creditIncomeBonus > 0) { devs += s.creditIncomeBonus; devIncome += s.creditIncomeBonus; }
        if (devIncome > 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_STRUCTURES"), BarColor(F(devIncome), StringEnrichment.ColorKey.NONE));
        float devUpkeep = civ.CalculateNodeDevelopmentUpKeep(includeDefensiveStructures: false);
        if (devUpkeep != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_DEVELOPMENTS_UPKEEP"), BarColor(F(devUpkeep), StringEnrichment.ColorKey.NONE));
        t.Push(BarColor(BarLoc("TOOLTIP_EMPIRE_ECONOMY_SUBTOTAL_DEVELOPMENTS"), StringEnrichment.ColorKey.CREDITS),
            BarColor(F(devs), devs < 0f ? StringEnrichment.ColorKey.NEGATIVE : StringEnrichment.ColorKey.CREDITS));
        t.Untab();

        // Mismos totales que SWFEmpireTopBar.SendEmpireData (se redondean igual)
        float netFleet = (float)Math.Ceiling(civ.CalculateNetFleetUpkeep(0f));
        float agents = civ.CalculateAgentUpkeep();
        float leaders = (float)Math.Ceiling(civ.CalculateTotalLeadersUpkeep());
        float services = netFleet + agents + leaders;
        if (services != 0f)
        {
            t.Empty();
            t.Push(BarLoc("TOOLTIP_EMPIRE_SERVICES"));
            t.Tab();
            if (netFleet != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_FLEETS_UPKEEP"), BarColor(F(netFleet), StringEnrichment.ColorKey.NONE));
            if (agents != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_AGENT_UPKEEP"), BarColor(F(agents), StringEnrichment.ColorKey.NONE));
            if (leaders != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_LEADERS_UPKEEP"), BarColor(F(leaders), StringEnrichment.ColorKey.NONE));
            t.Push(BarLoc(BarColor("TOOLTIP_EMPIRE_SERVICES_SUBTOTAL", StringEnrichment.ColorKey.CREDITS)), BarColor(F(services), StringEnrichment.ColorKey.NEGATIVE));
            t.Untab();
        }
        t.Empty();
        int total = TopBarNetCredits(civ);   // la misma cifra que muestra la barra
        t.Push(BarColor(BarLoc("TOOLTIP_TOTAL_INCOME"), StringEnrichment.ColorKey.CREDITS),
            BarColor(F(total), total < 0f ? StringEnrichment.ColorKey.NEGATIVE : StringEnrichment.ColorKey.CREDITS));
        return t.Lines;
    }

    // TooltipGenerator.GetTooltipEmpireCommandPoints
    private static List<BarraLineaDto> BarraPuntosMando(MajorCivilization civ)
    {
        var t = new BarraTip();
        t.Push(BarLoc("TOOLTIP_EMPIRE_COMMAND_POINTS_LINE_1"));
        t.Empty();
        t.Push(string.Format(BarLoc("TOOLTIP_EMPIRE_COMMAND_POINTS_LINE_2"), ShipBlueprint.SHIP_COMMAND_POINT_FACTOR));
        t.Empty();
        t.Push(BarLoc("TOOLTIP_EMPIRE_COMMAND_POINTS_LINE_3"));
        t.Tab();
        float support = civ.CalculateFleetSupport(addPerkBonus: true);
        float baseCp = civ.CalculateBaseFleetSupport();
        float achievements = civ.CalculateFleetSupportFromAchievements();
        float fromStructures = civ.CalculateFleetSupportFromStructures();
        float sum = baseCp + achievements + fromStructures;
        string N(float v) => BarColor(v.ToString(), StringEnrichment.ColorKey.NONE);
        if (baseCp > 0f) t.Push(Localization.Get().GetText("TOOLTIP_COMMAND_POINTS_BASE"), N(baseCp));
        if (fromStructures > 0f)
        {
            var porEstructura = new Dictionary<ColonyStructureType, float>();
            foreach (var col in civ.colonies)
                foreach (var s in col.structures)
                    porEstructura[s] = porEstructura.GetValueOrDefault(s) + s.fleetSupportBonus;
            foreach (var d in civ.developments)
                foreach (var s in d.structures)
                    porEstructura[s] = porEstructura.GetValueOrDefault(s) + s.fleetSupportBonus;
            foreach (var kv in porEstructura)
                if (kv.Value > 0f) t.Push(kv.Key.GetName(), N(kv.Value));
        }
        if (achievements > 0f)
        {
            // El logro de comunicaciones de mayor valor (como el original)
            string left = string.Empty;
            float best = 0f;
            foreach (var key in new[] { "techachievement_hyperspace_communications", "techachievement_subspace_communications", "techachievement_tachyon_communications" })
            {
                if (!civ.HasAchievement(key)) continue;
                float v = civ.GetAchievementValue(key);
                if (v > best) { best = v; left = SerializedData<TechAchievement>.Get(key).GetName(); }
            }
            t.Push(left, N(achievements));
        }
        float perk = sum * (float)civ.GetRacialPerkValue("perk_command_points_bonus");
        if (perk > 0f) t.Push(Localization.Get().GetText("TOOLTIP_COMMAND_POINTS_PERK"), N(perk));
        float leader = sum * civ.GetGeneralLeaderBonusValue(LeaderBonus.TYPE_COMMAND_POINTS, 0f) / 100f;
        if (leader > 0f) t.Push(Localization.Get().GetText("GENERAL_STRING_LEADER_BONUS"), N(leader));
        t.Push(BarColor(BarLoc("TOOLTIP_EMPIRE_CP_PRODUCED"), StringEnrichment.ColorKey.SHIPS),
            BarColor(support.ToString(), support == 0f ? StringEnrichment.ColorKey.CREDITS : StringEnrichment.ColorKey.SHIPS));
        t.Untab();

        float used = 0f;
        if (civ.fleets.Count != 0)
        {
            t.Empty();
            t.Push(BarLoc("TOOLTIP_EMPIRE_COMMAND_POINTS_LINE_4"));
            t.Tab();
            var costo = new Dictionary<ShipHullType, float>();
            var cuenta = new Dictionary<ShipHullType, int>();
            foreach (var fleet in civ.fleets)
                foreach (var bp in civ.knownBlueprints)
                {
                    int n = fleet.GetShipsCountByBlueprint(bp);
                    if (n <= 0) continue;
                    float c = n * bp.GetSupportCost();
                    costo[bp.hull] = costo.GetValueOrDefault(bp.hull) + c;
                    cuenta[bp.hull] = cuenta.GetValueOrDefault(bp.hull) + n;
                    used += c;
                }
            foreach (var bp in civ.knownBaseBlueprints)
            {
                if (bp.IsObsolete()) continue;
                int n = civ.developments.Count(d => d.GetBuildedStructure() != null && d.GetBuildedStructure().shipTemplate == bp.template);
                float c = n * bp.GetSupportCost();
                costo[bp.hull] = costo.GetValueOrDefault(bp.hull) + c;
                cuenta[bp.hull] = cuenta.GetValueOrDefault(bp.hull) + n;
                used += c;
            }
            foreach (var kv in costo)
                if (kv.Value > 0f)
                    t.Push(kv.Key.GetName() + (cuenta[kv.Key] > 1 ? " (" + cuenta[kv.Key] + ")" : ""), BarColor("" + kv.Value, StringEnrichment.ColorKey.NONE));
        }
        if (used > 0f) t.Push(BarColor(BarLoc("TOOLTIP_EMPIRE_CP_USED"), StringEnrichment.ColorKey.SHIPS), BarColor("" + used, StringEnrichment.ColorKey.SHIPS));
        if (civ.fleets.Count != 0)
        {
            t.Untab();
            t.Empty();
            float left = Math.Max(0f, support + civ.CalculateTotalFleetSupportCost());
            float over = Math.Abs(Math.Min(0f, civ.CalculateTotalFleetSupportCost() + support));
            string lbl = BarLoc("TOOLTIP_EMPIRE_COMMAND_POINTS_REMAINING");
            if (left > 0f) t.Push(BarColor(lbl, StringEnrichment.ColorKey.SHIPS), BarColor(left.ToString("0.##"), StringEnrichment.ColorKey.SHIPS));
            if (over > 0f) t.Push(BarColor(lbl, StringEnrichment.ColorKey.SHIPS), BarColor("-" + over.ToString("0.##"), StringEnrichment.ColorKey.NEGATIVE));
        }
        return t.Lines;
    }

    // TooltipGenerator.GetTooltipEmpireSecurity
    private static List<BarraLineaDto> BarraSeguridad(MajorCivilization civ)
    {
        var t = new BarraTip();
        t.Push(BarLoc("ID_EMPIRE_SECURITY"));
        t.Tab();
        float perk = (float)civ.GetRacialPerkValue("perk_counterespionage_leveling_rate") * 100f;
        if (perk != 0f) t.Full(BarLoc("FE_PERK_SECURITY_BONUS"), "", (perk >= 0f ? "+" : "") + perk.ToString("0") + "%");
        t.Full(BarLoc("FE_AVERAGE_COLONIAL_SECURITY_BONUS"), "", "+" + (civ.GetAverageColonialSecurity() * 100f).ToString("0") + "%");
        if (civ.HasGeneralLeaderBonus(LeaderBonus.TYPE_SECURITY))
            t.Full(BarLoc("GENERAL_STRING_LEADER_BONUS"), "", "+" + civ.GetGeneralLeaderBonusValue(LeaderBonus.TYPE_SECURITY, 0f).ToString("0") + "%");
        if (civ.GetCounterEspionageBonus() != 0f)
            t.Full(BarLoc("FE_COUNTER_ESPIONAGE_SECURITY_BONUS"), "", "+" + (civ.GetCounterEspionageBonus() * 100f).ToString("0") + "%");
        var estructuras = civ.colonies.SelectMany(c => c.structures.Where(s => s.empireSecurityBonus != 0f)).OrderBy(s => s.empireSecurityBonus).ToList();
        foreach (var s in estructuras) t.Full(s.GetName(), "", "+" + (s.empireSecurityBonus * 100f).ToString("0") + "%");
        t.Untab();
        t.Empty();
        float rating = civ.GetEmpireSecurity();
        int level = TopBarSecurityLevel(rating);
        rating = (float)Math.Round(rating * 100f, 2);
        var se = StringEnrichment.Get();
        t.Full(se.ToFlashColored("FE_TOTAL_SECURITY_BONUS", "color_security").Replace(" [Level]", ""), "",   // el texto del UCP trae «[Level]» y el nivel ya va a la derecha
            se.ToFlashColored((rating >= 0f ? "+" : "") + rating.ToString("0") + "% (" + Localization.Get().GetText("UPPER:FE_LEVEL") + " " + level + ")", "color_security"));
        return t.Lines;
    }

    // TooltipGenerator.GetTooltipEmpireResearch
    private static List<BarraLineaDto> BarraInvestigacion(MajorCivilization civ)
    {
        var t = new BarraTip();
        t.Push(BarLoc("TOOLTIP_EMPIRE_RESEARCH_LINE_1"));
        t.Empty();
        t.Push(BarLoc("TOOLTIP_EMPIRE_RESEARCH_LINE_2"));
        t.Empty();
        t.Push(BarLoc("TOOLTIP_RESEARCH_PRODUCED_BY_EMPIRE"));
        t.Tab();
        float intel = civ.CalculateResearchPointsFromPopulationFromHeightenedIntelligence();
        float pop = civ.CalculateResearchPointsFromPopulation() - intel;
        float buildings = civ.CalculateResearchPointsFromBuildings();
        float devs = civ.CalculateResearchPointsFromDevelopments();
        float resources = civ.CalculateResearchPointsFromResources();
        float indep = civ.CalculateResearchPointsFromIndependentAllies();
        float treaty = TopBarInternalFloat(civ.diplomacy, "GetResearchTreatyIncome");
        float leader = (float)Math.Round(civ.CalculateFixedEmpireResearchPoints() * civ.GetGeneralLeaderBonusValue(LeaderBonus.TYPE_RESEARCH, 0f) / 100f, 2);
        float total = (float)Math.Round(civ.CalculateResearchPoints() + treaty, 2);
        string N(float v) => BarColor(v.ToString("0.##"), StringEnrichment.ColorKey.NONE);
        if (pop > 0f) t.Push(BarLoc("GENERAL_STRING_POPULATION"), N(pop));
        if (intel != 0f) t.Push(BarLoc("GENERAL_STRING_HEIGHTENED_INTELLIGENCE"), N(intel));
        if (buildings > 0f) t.Push(BarLoc("GENERAL_STRING_BUILDINGS"), N(buildings));
        if (devs > 0f) t.Push(BarLoc("DEVELOPMENTS"), N(devs));
        if (resources > 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_RESOURCES"), N(resources));
        if (indep > 0f) t.Push(BarLoc("FE_INDEPENDENT_PLANETS_TITLE"), N(indep));
        if (leader > 0f) t.Push(Localization.Get().GetText("GENERAL_STRING_LEADER_BONUS"), N(leader));
        if (treaty > 0f) t.Push(Localization.Get().GetText("UCP_TOOLTIP_EMPIRE_RESEARCH_TREATIES"), N(treaty));
        t.Untab();
        t.Empty();
        t.Push(BarColor(BarLoc("TOOLTIP_TOTAL_RESEARCH"), StringEnrichment.ColorKey.RESEARCH), BarColor(total.ToString("0.##"), StringEnrichment.ColorKey.RESEARCH));
        float future = civ.GetFutureTechBonus();
        if (future != 0f)
        {
            t.Empty();
            t.Push(BarColor(BarLoc("UPC_FUTURE_TECH_BONUS"), StringEnrichment.ColorKey.RESEARCH), BarColor("+" + future.ToString("0.###") + "%", StringEnrichment.ColorKey.RESEARCH));
        }
        return t.Lines;
    }

    // TooltipGenerator.GetTooltipEmpireResources (recursos estratégicos comerciables)
    private static List<BarraLineaDto> BarraRecursos(MajorCivilization civ)
    {
        var t = new BarraTip();
        SerializedData<PlanetaryResourceType>.ToArray(out var all);
        if (!all.Any(r => r.isTradeable && civ.GetRawTradeableResourceProduction(r) > 0))
        {
            t.Push(Localization.Get().GetText("TRADEABLE_RESOURCE_DESCRIPTION"));
            return t.Lines;
        }
        t.Push(Localization.Get().GetText("TOOLTIP_TRADEABLE_RESOURCE_STRATEGIC"));
        t.Full("", Localization.Get().GetText("TOOLTIP_TRADEABLE_RESOURCE_OWN"), Localization.Get().GetText("TOOLTIP_TRADEABLE_RESOURCE_DEALS"));
        foreach (var r in all)
        {
            if (!r.isTradeable) continue;
            int count = civ.GetTradeableResourceCount(r);
            int raw = civ.GetRawTradeableResourceProduction(r);
            if (count == 0 && raw == 0) continue;
            int imports = civ.GetTradeableResourceImports(r);
            int exports = civ.GetTradeableResourceExports(r);
            int net = raw + imports - exports;
            string name = Localization.Get().GetText(r.name);
            string left = net + " " + StringEnrichment.Get().StrBinding(name) + " " + name;
            string right = "";
            if (imports > 0) right += "+" + BarColor(imports.ToString(), StringEnrichment.ColorKey.FOOD);
            if (imports > 0 && exports > 0) right += ", ";
            if (exports > 0) right += "-" + BarColor(exports.ToString(), StringEnrichment.ColorKey.NEGATIVE);
            if (right.Length == 0) right = "0";
            string center = raw > 0 ? BarColor(raw.ToString(), StringEnrichment.ColorKey.FOOD) : raw.ToString();
            t.Full(left, center, right);
            t.Separator();
        }
        return t.Lines;
    }
}
