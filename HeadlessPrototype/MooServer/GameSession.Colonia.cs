using System.Text.Json;
using System.Reflection;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Leaders;
using Backend.Research;
using Backend.Settlements;

namespace MooServer;

/// Lo que cambia en esta colonia (o en el imperio: command) al tener el edificio, medido con las funciones del juego.
public sealed record ColGananciaDto(string Kind, float Amount);

/// Datos de un elemento de construcción o edificio que la lista muestra además de costo y turnos.
/// Effects: textos del juego (SerializedData.GetStats). Advisors: carpeta del consejero que lo recomienda (AI/Advisor.cs).
public sealed record ColItemInfoDto(string Key, List<ColGananciaDto> Gains, List<List<MpRunDto>> Effects, List<MpRunDto> Description,
    List<string> Advisors, int Attack = 0, int Defense = 0, List<ColArmaDto>? Weapons = null);

public sealed record ColArmaDto(string Name, string Icon, int Count);

public sealed record ColPlantillaItemDto(string Name, string Icon, bool Built, string? Note = null);
/// Plantilla de autobuild: su descripción del juego y, en su orden, los edificios que ya están y los que siguen.
public sealed record ColPlantillaDto(int Id, string Name, string Description, List<ColPlantillaItemDto> Items, List<string>? Notes = null, List<ColPlantillaItemDto>? Skipped = null);

/// Totales de la colonia si se moviera el trabajador, sin moverlo.
public sealed record ColMovimientoDto(int ResearchPoints, int FoodNetDelta, int FoodGrowthTurns, int ProductionPoints, int CurrentProductionTurns, int NetCredits);

/// Lo que una orden de colonia puede cambiar fuera de su pantalla: barra superior y widget del mapa.
public sealed record ColResumenDto(PlayerSummary Player, List<PendienteDto> Pending);

// Pantallas Colony y Empire: desglose de cada cifra, efecto de lo construible, plantillas, repetición y vista previa de un trabajador.
public sealed partial class GameSession
{
    private partial bool TryDispatchColonia(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "colony_tooltips":
                result = ColTooltips(F2RequireOwnedColony(Program.GetRequiredInt(p, "colonyId")));
                return true;
            case "colony_items_info":
                result = ColItemsInfo(F2RequireOwnedColony(Program.GetRequiredInt(p, "colonyId")));
                return true;
            case "colony_templates":
                result = ColPlantillas(F2RequireOwnedColony(Program.GetRequiredInt(p, "colonyId")));
                return true;
            case "colony_move_preview":
                result = ColVistaPrevia(F2RequireOwnedColony(Program.GetRequiredInt(p, "colonyId")),
                    Program.GetRequiredInt(p, "fromWorkType"), Program.GetRequiredInt(p, "tileIndex"),
                    Program.GetRequiredInt(p, "toWorkType"), Program.GetBool(p, "moveInBulk", false));
                return true;
            case "colony_repeat_item":
                result = ColRepetir(Program.GetRequiredInt(p, "colonyId"), Program.GetRequiredInt(p, "queueIndex"),
                    Program.GetBool(p, "repeat", true), Program.GetString(p, "expectedKey"));
                return true;
            case "player_summary":
                result = new ColResumenDto(BuildPlayerSummary(RequireLocalCiv()), MpPendientes(RequireLocalCiv()));
                return true;
            default:
                result = null;
                return false;
        }
    }

    // MARK: - Repetir (Backend.Settlements/RepeatProduction)

    private F2ColonyViewDto ColRepetir(int colonyId, int queueIndex, bool repeat, string? expectedKey)
    {
        var col = F2RequireOwnedColony(colonyId);
        ColaExigirSinRevuelta(col);
        var motor = col.GetProductionQueueItems();
        var ext = ColaExt(col.ID);
        int enExt = queueIndex - motor.Count;
        if (queueIndex < 0 || enExt >= ext.Count) throw new ArgumentOutOfRangeException(nameof(queueIndex), "There is nothing at that place in the queue.");
        var b = enExt < 0 ? motor[queueIndex].Buildable : ColaBuildable(ext[enExt]);
        if (b == null || (expectedKey != null && b.GetIdentifierAsString() != expectedKey)) return F2GetColonyView(colonyId);
        // El motor solo respeta la repetición de una nave suelta (Colony, fin de turno); un lote se retira de la cola al terminar
        if (b is not ShipBlueprint and not ShipRaceProductionItem) throw new InvalidOperationException("Only single ships can repeat.");
        if (enExt < 0) ColaEnviar(new RepeatProduction(col, queueIndex, repeat));
        else ext[enExt] = ext[enExt] with { Repeat = repeat };
        DrainNetworkPackets();
        return F2GetColonyView(colonyId);
    }

    // MARK: - Vista previa de mover un trabajador (Colony.RunUpdateProductionWorkers sin mensajes ni cambios)

    private static readonly FieldInfo? ColFoodDelta = typeof(Colony).GetField("turnFoodDelta", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);

    private ColMovimientoDto ColVistaPrevia(Colony col, int from, int tileIndex, int to, bool bulk)
    {
        var a = F2WorkTypeToSquareType((Colony.WorkType)from);
        var b = F2WorkTypeToSquareType((Colony.WorkType)to);
        var grid = col.ColonizedPlanet.productionGrid;
        if (a == ProductionSquare.SquareType.None || b == ProductionSquare.SquareType.None) throw new ArgumentException("Unknown job.");
        var antes = grid.SquareListContainer.Values.SelectMany(l => l).Select(s => (s, s.Occupant)).ToList();
        var comida = col.ColonizedPlanet.homeStar.GetColonies(col.Owner).Select(c => (c, ColFoodDelta?.GetValue(c))).ToList();
        // Colony.SetFoodDelta avisa a los logros: con uno temporal ya cumplido, una vista previa no puede desbloquear nada
        var civ = (MajorCivilization)col.Owner;
        var logros = civ.achievementManager;
        civ.achievementManager = new Backend.Achievements.AchievementManager(civ) { ACH_EARLY_20_FOODPOINTS_ACHIEVED = true };
        try
        {
            if (a != b && !col.IsInRevolt)
            {
                var origen = grid.GetCitizensFrom(a);
                var fila = grid.SquareListContainer[a].FirstOrDefault(s => s.Index == tileIndex)?.Occupant;
                int pos = fila == null ? -1 : origen.IndexOf(fila);
                int libres = ProductionGrid.GetAvailableTiles(col.ColonizedPlanet, b, col.Owner) - grid.GetCitizenCount(b);
                if (pos >= 0 && ProductionGrid.GetAvailableTiles(col.ColonizedPlanet, b, col.Owner) > 0)
                {
                    var tomados = bulk ? origen.GetRange(pos, origen.Count - pos) : new List<Citizen> { fila! };
                    var destino = grid.GetCitizensFrom(b);
                    origen.RemoveAll(tomados.Contains);
                    if (tomados.Count == 1 && libres <= 0)
                    {
                        origen.Add(destino[^1]);   // sin lugar: cambia de puesto con el último
                        destino.RemoveAt(destino.Count - 1);
                    }
                    else if (tomados.Count > libres)
                    {
                        origen.AddRange(tomados.Skip(Math.Max(0, libres)));
                        tomados = tomados.Take(Math.Max(0, libres)).ToList();
                    }
                    destino.AddRange(tomados);
                    grid.AssignCitizens(a, origen);
                    grid.AssignCitizens(b, destino);
                    col.Owner.BalanceSystemFood(col.ColonizedPlanet.homeStar, reportToFrontEnd: false);
                }
            }
            return new ColMovimientoDto((int)Math.Floor(col.GetResearchPoints()), (int)Math.Floor(col.TurnFoodDelta), col.GetPopulationGrowthETA(),
                (int)Math.Floor(col.GetProductionPoints()), col.GetCurrentProductionETA(),
                (int)((col.GetCreditOutput() - col.GetUpkeepValue()) * (1f - (col.IsBlockaded ? Colony.BLOCKADE_INCOME_HIT : 0f))));
        }
        finally
        {
            civ.achievementManager = logros;
            foreach (var (s, o) in antes) s.Occupant = o;
            foreach (var (c, v) in comida) ColFoodDelta?.SetValue(c, v);
            foreach (var (c, _) in comida) c.GetProductionPoints();   // recalcula autoCleanupPollution
        }
    }

    // MARK: - Qué hace cada elemento

    private List<ColItemInfoDto> ColItemsInfo(Colony col)
    {
        var u = RequireUniverse();
        // Solo las recomendaciones que el juego calcula (la de producción siempre devuelve nada)
        var picks = new Dictionary<string, List<string>>();
        void pick(string advisor, Func<Colony, IBuildable?> f)
        {
            IBuildable? b = null;
            try { b = f(col); } catch { }
            if (b == null) return;
            string k = b.GetIdentifierAsString();
            (picks.TryGetValue(k, out var l) ? l : picks[k] = new()).Add(advisor);
        }
        pick("Military", AI.Advisor.GetMilitaryRecomendationForColony);
        pick("Economic", AI.Advisor.GetProductionRecomendationForColony);
        pick("Science", AI.Advisor.GetScientificRecomendationForColony);
        pick("Social", AI.Advisor.GetSocialRecomendationForColony);

        static List<List<MpRunDto>> efectos(IBuildable b)
        {
            try { return (b.GetStats(true) ?? new()).Where(s => !string.IsNullOrWhiteSpace(s)).Select(s => MpRich(LocalizeOrRaw(s))).ToList(); }
            catch { return new(); }
        }
        ColItemInfoDto info(IBuildable b, List<ColGananciaDto> gains) => new(b.GetIdentifierAsString(), gains, efectos(b),
            MpRich(LocalizeOrRaw(b.GetDescription())), picks.GetValueOrDefault(b.GetIdentifierAsString()) ?? new());

        var res = new List<ColItemInfoDto>();
        var construidos = col.GetStructures();
        foreach (var s in construidos) res.Add(info(s, ColGanancias(col, s)));
        foreach (var s in col.GetAvailableStructures(true)) if (!construidos.Contains(s)) res.Add(info(s, ColGanancias(col, s)));
        foreach (var pr in col.GetAvailableProjects(true)) res.Add(info(pr, new()));
        foreach (var b in col.GetAvailableShips(true).Concat(ColaAbandonados(col)))
        {
            if (ColaDiseno(b) is not int id || u.GetObject<ShipBlueprint>(id) is not { } bp) continue;
            res.Add(info(b, new()) with
            {
                Attack = (int)bp.GetAttackRating(),
                Defense = (int)bp.GetDefenseRating(),
                Weapons = bp.weapons.Where(w => w?.module != null && w.count > 0).GroupBy(w => w.module.key)
                    .Select(g => new ColArmaDto(LocalizeOrRaw(g.First().module.GetName()), g.First().module.icon ?? string.Empty, g.Sum(w => w.count))).ToList()
            });
        }
        return res;
    }

    /// Diferencia de la colonia con el edificio y sin él. Se mide y se deja todo como estaba.
    private static List<ColGananciaDto> ColGanancias(Colony col, ColonyStructureType s)
    {
        bool construido = col.structures.Contains(s);
        (string, float)[] medir() => new[]
        {
            ("food", col.GetFoodProduction()), ("research", col.GetResearchPoints()), ("production", col.GetLocalProductionPoints()),
            ("credits", col.GetCreditOutput() - col.GetIncomeFromTradeGoods()), ("population", (float)col.MaxPopulation), ("morale", col.Morale * 100f),
            ("pollution", col.GetPollutionProduced(false) - col.ColonizedPlanet.GetPollutionAbsorption()),
            ("security", s.securityBonus + s.systemSecurityBonus + s.empireSecurityBonus != 0f ? col.GetSecurityRating() * 100f : 0f), ("marines", MathF.Floor(col.GetMarinesCapacity())),
            ("command", s.fleetSupportBonus != 0f ? col.Owner.CalculateFleetSupport(addPerkBonus: true) : 0f),
        };
        try
        {
            var actual = medir();
            var otro = actual;
            ColConEdificio(col, s, () => otro = medir());
            return actual.Zip(otro, (x, y) => new ColGananciaDto(x.Item1, MathF.Round(construido ? x.Item2 - y.Item2 : y.Item2 - x.Item2, x.Item1 is "security" or "morale" ? 0 : 1)))
                .Where(g => MathF.Abs(g.Amount) >= 0.1f).ToList();
        }
        catch { return new(); }
    }

    /// Mide con el edificio puesto (o sin él, si ya está) y, si cambia el bioma, sin los edificios que no van en el nuevo (Colony.RefreshStructureCompatibilities).
    /// Deja la colonia como estaba.
    private static void ColConEdificio(Colony col, ColonyStructureType? s, Action medir, PlanetBiomeType? bioma = null)
    {
        var planet = col.ColonizedPlanet;
        var biomaOriginal = planet.biome;
        var grid = col.ColonizedPlanet.productionGrid;
        var originales = col.structures;
        var salidas = grid.SquareListContainer.Values.SelectMany(l => l).Select(sq => (sq, sq.output)).ToList();
        var gravedad = s?.key == "structure_gravity_generators" ? col.Citizens.Select(c => (c, G: c.GetGravityModifier())).ToList() : null;
        void casillas(ColonyStructureType e, int signo)
        {
            foreach (var (t, n) in new[] { (ProductionSquare.SquareType.Industry, e.productionTileBonus), (ProductionSquare.SquareType.Food, e.foodTileBonus), (ProductionSquare.SquareType.Research, e.researchTileBonus) })
                if (n != 0) foreach (var sq in grid.SquareListContainer[t]) sq.output += signo * n;
        }
        try
        {
            col.structures = new HashSet<ColonyStructureType>(originales);   // copia: el conjunto del juego no se toca
            if (s != null && originales.Contains(s)) { col.structures.Remove(s); casillas(s, -1); }
            else if (s != null)
            {
                foreach (var v in originales.Where(s.IsUpgrade)) { col.structures.Remove(v); casillas(v, -1); }   // reemplaza a la versión anterior
                col.structures.Add(s); casillas(s, 1);
                gravedad?.ForEach(g => g.c.GravityEffect = 1f);
            }
            if (bioma != null)
            {
                planet.biome = bioma;
                foreach (var v in col.structures.Where(v => v != s && !v.IsCompatible(planet, col.Owner)).ToList()) { col.structures.Remove(v); casillas(v, -1); }
            }
            medir();
        }
        finally
        {
            planet.biome = biomaOriginal;
            col.structures = originales;
            foreach (var (sq, o) in salidas) sq.output = o;
            gravedad?.ForEach(g => g.c.GravityEffect = g.G);
        }
    }

    // MARK: - Plantillas de autobuild

    private List<ColPlantillaDto> ColPlantillas(Colony col)
    {
        string shipFolder = ResolveShipAssetFolder(col.Owner.race);
        var construidos = col.GetStructures();
        var disponibles = col.GetAvailableStructures(true).Cast<IBuildable>().Concat(col.GetAvailableProjects(true)).Select(b => b.GetIdentifierAsString()).ToHashSet();
        var todas = SerializedData<AutoBuildQueue>.ToArray();
        var res = new List<ColPlantillaDto>();
        for (int i = 0; i < todas.Length; i++)
        {
            var items = new List<ColPlantillaItemDto>();
            string d = MpPlain(MpRich(LocalizeOrRaw(todas[i].description)));
            if (todas[i].key == AdaClave)   // GameSession.Adaptive.cs
            {
                var (notas, elegidos, descartados) = AdaPlantilla(col, shipFolder);
                res.Add(new ColPlantillaDto(i, LocalizeOrRaw(todas[i].name), d, elegidos, notas, descartados));
                continue;
            }
            foreach (var key in todas[i].items.Distinct())
            {
                IBuildable? b = SerializedData<ColonyStructureType>.Has(key) ? SerializedData<ColonyStructureType>.Get(key)
                    : SerializedData<ColonyProject>.Has(key) ? SerializedData<ColonyProject>.Get(key) : null;
                bool hecho = b is ColonyStructureType s && construidos.Contains(s);
                if (b == null || (!hecho && !disponibles.Contains(key))) continue;   // sin la tecnología todavía, o no va en este planeta
                items.Add(new ColPlantillaItemDto(LocalizeOrRaw(b.GetName()), b.GetIcon(shipFolder, "holographic") ?? string.Empty, hecho));
            }
            res.Add(new ColPlantillaDto(i, LocalizeOrRaw(todas[i].name), d == todas[i].description ? string.Empty : d, items));
        }
        return res;
    }

    // MARK: - Tooltips (TooltipGenerator.GetTooltipColony*)

    private Dictionary<string, List<BarraLineaDto>> ColTooltips(Colony col) => new()
    {
        ["credits"] = ColTipCreditos(col),
        ["research"] = ColTipInvestigacion(col),
        ["food"] = ColTipComida(col),
        ["production"] = ColTipProduccion(col),
        ["morale"] = ColTipMoral(col),
        ["marines"] = ColTipMarines(col),
        ["population"] = ColTipPoblacion(col),
        ["security"] = ColTipSeguridad(col),
        ["pollution"] = ColTipContaminacion(col),
    };

    private const StringEnrichment.ColorKey ColNada = StringEnrichment.ColorKey.NONE;
    private const StringEnrichment.ColorKey ColNeg = StringEnrichment.ColorKey.NEGATIVE;
    private static string ColF(float v) => v.ToString("0.##");

    /// Las dos líneas de explicación con que abren todos.
    private static BarraTip ColTip(string clave)
    {
        var t = new BarraTip();
        t.Push(BarLoc($"TOOLTIP_COLONY_{clave}_LINE_1"));
        t.Empty();
        return t;
    }

    private static void ColAliado(BarraTip t, Colony col, float valor, StringEnrichment.ColorKey color)
    {
        if (valor != 0f && col.ColonizedPlanet.homeStar.GetCivilizations().OfType<IndependentCivilization>().FirstOrDefault() is { } indep)
            t.Push(BarLoc(Localization.Get().GetText(indep.race.empireName)), BarColor(ColF(valor), valor > 0f ? color : ColNeg));
    }

    private static List<BarraLineaDto> ColTipCreditos(Colony col)
    {
        const StringEnrichment.ColorKey c = StringEnrichment.ColorKey.CREDITS;
        var t = ColTip("CREDITS");
        t.Push(BarLoc("TOOLTIP_COLONY_CREDITS_INCOME"));
        t.Tab();
        float perk = col.GetIncomeFromPerk(), pop = col.GetIncomeFromPopulation() - perk;
        if (pop > 0f) t.Push(BarLoc("GENERAL_STRING_POPULATION"), ColF(pop));
        if (perk != 0f) t.Push(BarLoc("POLLUTION_REDUCTION_PERK"), ColF(perk));
        if (col.GetIncomeFromStructures() > 0f) t.Push(BarLoc("GENERAL_STRING_BUILDINGS"), ColF(col.GetIncomeFromStructures()));
        if (col.GetIncomeFromTradeGoods() > 0f) t.Push(BarLoc("GENERAL_STRING_PRODUCTION"), ColF(col.GetIncomeFromTradeGoods()));
        if (col.GetIncomeFromResources() > 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_RESOURCES"), ColF(col.GetIncomeFromResources()));
        if (col.HasLeaderBonus(LeaderBonus.TYPE_COLONY_CREDITS)) t.Push(BarLoc("GENERAL_STRING_LEADER_BONUS"), ColF(col.CalcIncomeFromLeaderBonus()));
        ColAliado(t, col, col.GetIncomeFromIndependentAllies(), ColNada);
        t.Push(BarColor(BarLoc("POLLUTION_GENERATION_SUBTOTAL"), c), BarColor(ColF(col.GetCreditOutput()), c));
        t.Untab();
        t.Empty();
        t.Push(BarLoc("TOOLTIP_COLONY_CREDITS_COSTS"));
        t.Tab();
        float upkeep = col.GetBuildingsUpkeep(), unas = col.GetUnAssimilatedCitizenCost(), bloqueo = 0f;
        if (upkeep > 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_STRUCTURES_UPKEEP"), upkeep.ToString("-0.##"));
        if (unas > 0f) t.Push(BarLoc("TOOLTIP_UNASSIMILATED_COST"), unas.ToString("-0.##"));
        if (col.IsBlockaded && col.GetCreditOutput() - col.GetUpkeepValue() - unas is > 0f and var neto)
        {
            bloqueo = neto * Colony.BLOCKADE_INCOME_HIT;
            t.Push(BarLoc("BLOCKADE"), bloqueo.ToString("-0.##"));
        }
        t.Push(BarColor(BarLoc("POLLUTION_GENERATION_SUBTOTAL"), c), BarColor((upkeep + unas + bloqueo).ToString("-0.##"), ColNeg));
        t.Untab();
        t.Empty();
        float total = col.GetCreditOutput() - upkeep - bloqueo - unas;
        t.Push(BarColor(BarLoc("TOOLTIP_TOTAL_INCOME"), c), BarColor(ColF(total), total < 0f ? ColNeg : c));
        return t.Lines;
    }

    private static List<BarraLineaDto> ColTipInvestigacion(Colony col)
    {
        const StringEnrichment.ColorKey c = StringEnrichment.ColorKey.RESEARCH;
        var t = ColTip("SCIENCE");
        t.Push(BarLoc("TOOLTIP_COLONY_SCIENCE_INCOME"));
        t.Tab();
        float grav = col.RequiresGravityGenerators() ? col.CalculateLostOutput(ProductionSquare.SquareType.Research) : 0f;
        float pop = col.GetResearchFromPopulation(), edif = col.GetResearchFromStructures();
        float intel = col.Owner.HasAchievement("techachievement_heightened_intelligence")
            ? col.Researchers * col.Owner.GetAchievementValue("techachievement_heightened_intelligence") : 0f;
        t.Push(BarLoc("GENERAL_STRING_POPULATION"), BarColor(ColF(pop - intel + grav), c));
        t.Push(BarLoc("GENERAL_STRING_BUILDINGS"), BarColor(ColF(edif), c));
        if (col.HasLeaderBonus(LeaderBonus.TYPE_COLONY_RESEARCH))
            t.Push(BarLoc("GENERAL_STRING_LEADER_BONUS"), BarColor(ColF((pop + edif) * (col.GetLeaderBonusValue(LeaderBonus.TYPE_COLONY_RESEARCH, 0f) / 100f)), c));
        if (intel != 0f) t.Push(BarLoc("GENERAL_STRING_HEIGHTENED_INTELLIGENCE"), BarColor(ColF(intel), c));
        ColAliado(t, col, col.GetResearchFromIndependentAllies(), c);
        if (col.GetResearchFromResources() > 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_RESOURCES"), BarColor(ColF(col.GetResearchFromResources()), c));
        if (grav != 0f) t.Push(BarLoc("PLANET_PROP_GRAVITY"), BarColor("-" + ColF(grav), ColNeg));
        t.Untab();
        t.Empty();
        t.Push(BarColor(BarLoc("TOOLTIP_TOTAL"), c), BarColor(ColF(col.GetResearchPoints()), c));
        return t.Lines;
    }

    private static List<BarraLineaDto> ColTipComida(Colony col)
    {
        const StringEnrichment.ColorKey c = StringEnrichment.ColorKey.FOOD;
        var t = ColTip("FOOD");
        t.Push(BarLoc("TOOLTIP_COLONY_FOOD_INCOME"));
        t.Tab();
        float grav = col.RequiresGravityGenerators() ? col.CalculateLostOutput(ProductionSquare.SquareType.Food) : 0f;
        float edif = col.GetBaseFoodProduction(), pop = col.GetWorkerFoodProduction() + grav, plaga = col.GetPlagueModifier();
        float mult = (edif + pop) * col.GetStructuresFoodMultiplier();
        float lider = (edif + pop) * col.GetLeaderBonusValue(LeaderBonus.TYPE_COLONY_FOOD, 0f) / 100f;
        float recursos = col.GetFoodProductionFromResources();
        t.Push(BarLoc("GENERAL_STRING_BUILDINGS"), BarColor(ColF(edif), c));
        t.Push(BarLoc("FE_POPULATION"), BarColor(ColF(pop), c));
        if (col.GetStructuresFoodMultiplier() != 0f) t.Push(BarLoc("GENERAL_STRING_MODIFIERS"), BarColor(ColF(mult), mult >= 0f ? c : ColNeg));
        if (col.HasLeaderBonus(LeaderBonus.TYPE_COLONY_FOOD)) t.Push(BarLoc("GENERAL_STRING_LEADER_BONUS"), BarColor(ColF(lider), c));
        if (plaga != 1f) t.Push(BarLoc("GENERAL_STRING_PLAGUE"), BarColor(ColF((edif + pop + mult + lider) * (1f - plaga)), ColNeg));
        t.Push(BarLoc("GENERAL_STRING_CONSUMPTION"), BarColor(ColF(col.GetFoodConsumption()), ColNeg));
        if (recursos != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_RESOURCES"), BarColor(ColF(recursos), recursos > 0f ? c : ColNeg));
        ColAliado(t, col, col.GetFoodProductionFromIndependentAllies(), c);
        if (grav != 0f) t.Push(BarLoc("PLANET_PROP_GRAVITY"), BarColor("-" + ColF(grav), ColNeg));
        if (Colony.GetSystemCapitol(col.ColonizedPlanet.homeStar, col.Owner) != null)
        {
            float dif = col.TurnFoodDelta - col.GetNetFoodPoints();
            t.Push(BarLoc(dif > 0f ? "GENERAL_STRING_IMPORTS" : "GENERAL_STRING_EXPORTS"), BarColor(Utils.ClampDecimals(Math.Abs(dif), 1).ToString(), c));
        }
        t.Untab();
        t.Empty();
        t.Push(BarColor(BarLoc("TOOLTIP_TOTAL"), c), BarColor(ColF(col.TurnFoodDelta), c));
        t.Empty();
        t.Push(BarLoc("FE_COLONY_WIDGET_POPULATION_GROWTH"), $"{ColF(col.GetAccumulatedLifePoints())} / {ColF(col.GetRequiredLifePoints())}");
        return t.Lines;
    }

    private static List<BarraLineaDto> ColTipProduccion(Colony col)
    {
        const StringEnrichment.ColorKey c = StringEnrichment.ColorKey.PRODUCTION;
        var t = ColTip("PRODUCTION");
        float total = col.GetProductionPoints();
        t.Push(BarLoc("TOOLTIP_COLONY_PRODUCTION_INCOME"));
        t.Tab();
        float grav = col.RequiresGravityGenerators() ? col.CalculateLostOutput(ProductionSquare.SquareType.Industry) : 0f;
        float recursos = col.GetProductionFromResources(), aliados = col.GetProductionFromIndependentAllies(), crudo = col.GetRawIndustryProduction();
        float bono = col.GetLeaderBonusValue(LeaderBonus.TYPE_COLONY_PRODUCTION, 0f) / 100f;
        float edif = col.GetLocalProductionPoints() / (1f + bono) - crudo - recursos - aliados;
        t.Push(BarLoc("GENERAL_STRING_POPULATION"), BarColor(ColF(crudo + grav), c));
        t.Push(BarLoc("GENERAL_STRING_BUILDINGS"), BarColor(ColF(Utils.ClampDecimals(edif, 1)), c));
        if (bono > 0f) t.Push(BarLoc("GENERAL_STRING_LEADER_BONUS"), BarColor(ColF(bono * total / (1f + bono)), c));
        if (col.IsSystemCapitol()) t.Push(BarLoc("GENERAL_STRING_IMPORTS"), BarColor(ColF(col.GetImportedProduction()), c));
        if (recursos > 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_RESOURCES"), BarColor(ColF(recursos), c));
        ColAliado(t, col, aliados, c);
        if (grav != 0f) t.Push(BarLoc("PLANET_PROP_GRAVITY"), BarColor("-" + ColF(grav), ColNeg));
        t.Untab();
        if (col.autoCleanupPollution > 0f)
        {
            t.Empty();
            t.Push(BarLoc("FE_AUTO_CLEANUP"), BarColor(ColF(col.autoCleanupPollution / Colony.CLEANUP_RATE), ColNeg));
        }
        t.Empty();
        t.Push(BarColor(BarLoc("TOOLTIP_TOTAL"), c), BarColor(ColF(total), c));
        return t.Lines;
    }

    private static List<BarraLineaDto> ColTipMoral(Colony col)
    {
        const StringEnrichment.ColorKey c = StringEnrichment.ColorKey.MORALE;
        float perk = (float)col.Owner.GetRacialPerkValue("perk_morale_bonus");
        if (perk >= 1f)
        {
            var fija = new BarraTip();
            fija.Push(BarLoc("TOOLTIP_COLONY_MORALE_RACIAL_PERK_INVARIABLE"));
            return fija.Lines;
        }
        static string P(float v) => ColF(v * 100f) + "%";
        var t = ColTip("MORALE");
        t.Push(BarLoc("TOOLTIP_COLONY_MORALE_CALCULATION"));
        t.Tab();
        t.Push(BarLoc("TOOLTIP_COLONY_MORALE_RACE"), P(col.Owner.race.moralBase));
        if (col.Owner.HasAchievement("techachievement_virtual_reality_network"))
            t.Push(SerializedData<TechAchievement>.Get("techachievement_virtual_reality_network").GetName(), P(col.Owner.GetAchievementValue("techachievement_virtual_reality_network")));
        foreach (var s in col.structures.Where(s => s.moraleMultiplierBonus > 0f).Distinct()) t.Push(s.GetName(), P(s.moraleMultiplierBonus));
        foreach (var s in col.ColonizedPlanet.GetStar().GetColonies(col.Owner).SelectMany(x => x.structures).Where(s => s.moraleMultiplierBonusSystem > 0f).Distinct())
            t.Push(StringEnrichment.Format(BarLoc("TOOLTIP_COLONY_MORALE_SYSTEM_BUILDING"), s.GetName()), P(s.moraleMultiplierBonusSystem));
        float recursos = col.GetMoraleFromResources(), mezcla = col.GetMultiRacePenatly();
        if (recursos != 0f) t.Push(BarLoc("TOOLTIP_EMPIRE_ECONOMY_RESOURCES"), P(recursos));
        if (perk != 0f) t.Push(BarLoc(perk > 0f ? "TOOLTIP_COLONY_MORALE_RACIAL_PERK_LOW" : "TOOLTIP_COLONY_MORALE_RACIAL_PERK"), P(perk));
        if (col.Owner.HasStarSystemLeaderBonus(col.Placement.GetStar(), LeaderBonus.TYPE_COLONY_MORALE))
            t.Push(BarLoc("GENERAL_STRING_LEADER_BONUS"), "+" + ColF(col.GetLeaderBonusValue(LeaderBonus.TYPE_COLONY_MORALE, 0f)) + "%");
        if (col.Owner.taxation > Civilization.TaxationLevels.Zero && col.HasTaxingCapacity())
            t.Push(BarLoc("TOOLTIP_COLONY_MORALE_TAXES"), BarColor($"-{(int)col.Owner.taxation * 10}%", ColNeg));
        if (col.IsBlockaded) t.Push(BarLoc("TOOLTIP_COLONY_MORALE_BLOCKADED"), BarColor(P(col.Owner.race.moralBlockadedBonus), ColNeg));
        if (mezcla < 0f) t.Push(BarLoc("TOOLTIP_COLONY_MIXED_RACE_MORALE"), BarColor(P(mezcla), ColNeg));
        t.Untab();
        t.Empty();
        t.Push(BarColor(BarLoc("TOOLTIP_TOTAL_COLONY_MORALE"), c), BarColor(P(col.Morale), c));
        return t.Lines;
    }

    private static List<BarraLineaDto> ColTipMarines(Colony col)
    {
        const StringEnrichment.ColorKey c = StringEnrichment.ColorKey.GROUND_DEFENSES;
        var t = ColTip("DEFENCE");
        void tropa(string nombre, string siguiente, float n, float cap, string eta, float rating, float hp)
        {
            if (cap <= 0f) return;
            float bono = col.GetLeaderBonusValue(LeaderBonus.TYPE_GROUND_COMBAT_DEFENSE, 0f) / 100f + 1f;
            t.Push(BarLoc(nombre), BarColor($"{n} / {(int)cap}", c));
            t.Push(BarLoc(siguiente), BarColor(eta, c));
            t.Push(BarLoc("BONUS_COLONY_GROUND_COMBAT_RATING_NAME"), string.Format(Localization.Get().GetText("UCP_COLONY_DEFENDER_TOOLTIP"), (rating * 100f * bono).ToString("0"), hp.ToString("0")));
            t.Empty();
        }
        tropa("TOOLTIP_COLONY_DEFENCE_MARINES", "TOOLTIP_COLONY_DEFENCE_NEXT_MARINE_ETA", col.MarinesCount, col.GetMarinesCapacity(), col.GetNextMarineETA().ToString(),
            col.Owner.GetInfantryCombatRating(), col.Owner.GetInfantryHitPoints());
        tropa("TOOLTIP_COLONY_DEFENCE_ARMOR", "TOOLTIP_COLONY_DEFENCE_NEXT_ARMOR_ETA", col.ArmorCount, col.GetArmorCapacity(), col.GetNextArmorETA().ToString(),
            col.Owner.GetArmorCombatRating(), col.Owner.GetArmorHitPoints());
        return t.Lines;
    }

    private static List<BarraLineaDto> ColTipPoblacion(Colony col)
    {
        const StringEnrichment.ColorKey c = StringEnrichment.ColorKey.POPULATION;
        var t = ColTip("POPULATION");
        t.Push(BarLoc("TOOLTIP_COLONY_POPULATION_LINE_3"));
        t.Tab();
        t.Push(BarLoc("TOOLTIP_COLONY_POPULATION_TILES_FROM_SIZE"), BarColor(col.ColonizedPlanet.Size.maxTiles.ToString(), c));
        t.Push(BarLoc("TOOLTIP_COLONY_POPULATION_INHABITABLE_TILES"), BarColor(col.MaxPopulation.ToString(), c));
        return t.Lines;
    }

    // Colony.GetSecurityRating: base + imperio + edificios de la colonia y del sistema
    private static List<BarraLineaDto> ColTipSeguridad(Colony col)
    {
        static string P(float v) => (v >= 0f ? "+" : "") + (v * 100f).ToString("0") + "%";
        var t = new BarraTip();
        t.Push(BarLoc("ID_EMPIRE_SECURITY"), P(((MajorCivilization)col.Owner).GetEmpireSecurity()));
        foreach (var s in col.structures.Where(s => s.securityBonus != 0f)) t.Push(s.GetName(), P(s.securityBonus));
        foreach (var s in col.Placement.GetStar().GetColonies(col.Owner).SelectMany(x => x.structures).Where(s => s.systemSecurityBonus != 0f)) t.Push(s.GetName(), P(s.systemSecurityBonus));
        t.Empty();
        t.Push(BarLoc("TOOLTIP_TOTAL"), P(col.GetSecurityRating()));
        return t.Lines;
    }

    private static List<BarraLineaDto> ColTipContaminacion(Colony col) => ColCuentaContaminacion(col).Lineas;

    /// La cuenta de la contaminación: lo que se genera, lo que se limpia (negativo) y su texto.
    private static (List<BarraLineaDto> Lineas, float Genera, float Limpia) ColCuentaContaminacion(Colony col)
    {
        const StringEnrichment.ColorKey c = StringEnrichment.ColorKey.POLLUTION;
        var t = new BarraTip();
        t.Push(BarLoc("TOOLTIP_COLONY_EVENT_POLLUTION"));
        t.Empty();
        float genera = 0f, perk = 0f;
        if (!col.IsTerraforming())
        {
            float ind = col.GetLocalProductionPoints() * Colony.POLLUTION_RATE * col.GetPollutionMultiplierReduction();
            float pop = col.Population * Colony.CITIZEN_POLLUTION_RATE * col.GetPollutionMultiplierReduction();
            perk = (ind + pop) * (col.Owner.GetPollutionControl() - 1f);
            genera = ind + pop + Math.Max(0f, perk);
            t.Push(BarLoc("INDUSTRIAL_POLLUTION"), ColF(ind));
            if (pop != 0f) t.Push(BarLoc("POPULATION_POLLUTION"), ColF(pop));
            if (perk > 0f) t.Push(BarLoc("FE_PERK_MODIFIER"), ColF(perk));
            t.Push(BarColor(BarLoc("POLLUTION_GENERATION_SUBTOTAL"), c), BarColor(ColF(genera), c));
            t.Empty();
        }
        t.Push(BarLoc("POLLUTION_CLEANUP_TITLE"));
        t.Tab();
        float limpia = 0f;
        void quita(string nombre, float v) { if (v == 0f) return; limpia += v; t.Push(nombre, ColF(v)); }
        quita(BarLoc("FE_PERK_MODIFIER"), Math.Min(0f, perk));
        quita(BarLoc("PLANET_CLEANUP"), -col.ColonizedPlanet.GetPollutionAbsorption());
        foreach (var s in col.structures.Where(s => s.pollutionCleaningRate != 0f)) quita(s.GetName(), -s.pollutionCleaningRate);
        if (col.IsCleaningPollution()) quita(BarLoc("INDUSTRIAL_POLLUTION"), col.GetLocalProductionPoints() * Colony.CLEANUP_RATE);
        quita(BarLoc("FE_AUTO_CLEANUP"), -col.autoCleanupPollution);
        if (col.HasLeaderBonus(LeaderBonus.TYPE_COLONY_POLLUTION_CLEANUP))
            quita(BarLoc("LEADER_BONUS_CLEANUP"), -col.GetLeaderBonusValue(LeaderBonus.TYPE_COLONY_POLLUTION_CLEANUP, 0f));
        t.Push(BarColor(BarLoc("POLLUTION_CLEANUP_SUBTOTAL"), c), BarColor(ColF(limpia), c));
        t.Untab();
        t.Empty();
        t.Push(BarColor(BarLoc("PLANET_POLLUTION"), c), BarColor($"{(int)col.ColonizedPlanet.Pollution} / {col.ColonizedPlanet.Size.pollutionCapacity} ({ColF(genera + limpia)})", c));
        return (t.Lines, genera, limpia);
    }
}
