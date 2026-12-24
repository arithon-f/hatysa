using System.Globalization;
using System.Reflection;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Settlements;

namespace MooServer;

/// Autobuild «Adaptive» (mods/Adaptive Autobuild): elige midiendo qué aporta cada edificio en ese planeta, en cuánto se paga
/// y qué necesita el imperio. Solo existe si el mod está activo y solo manda en las colonias con esa plantilla. No construye naves.
public sealed partial class GameSession
{
    private const string AdaClave = "adaptive";
    private const float AdaHorizonte = 50f;   // turnos en que se mide el crecimiento de la población
    private const float AdaPlazo = 80f;       // turnos en que un edificio tiene que rendir más que vender la producción
    private const float AdaTerraformar = 2f;  // antes que en el original; medido: más planetas terraformados y la misma economía
    private const float AdaObraBase = 7f;     // turnos de obra desde los que mejorar una base orbital espera

    // Los edificios de victoria y el portal deciden la partida: quedan para el jugador
    private static readonly HashSet<string> AdaExcluidos = new() { "structure_scientific_victory_1", "structure_scientific_victory_2", "structure_scientific_victory_3", "structure_antarans_portal" };

    private sealed record AdaImperio(float Creditos, float Ciencia, float ProduccionMayor, bool Quiebra, float MandoUsado, float MandoTotal, bool MandoBajo, bool EnGuerra,
        Dictionary<Star, (float Nivel, string Texto)> Peligro, List<string> Notas);
    private sealed record AdaOpcion(IBuildable Item, float Valor, float Costo, List<(string Texto, float Peso)> Gana, string? Motivo, bool Defensa = false, bool Base = false, float Comida = 0f, float Produccion = 0f, float Creditos = 0f,
        string? Espera = null,   // por qué no compite todavía, aunque esté disponible
        string? Nota = null,     // va antes de lo que gana, sin reemplazar en cuánto se paga
        float Prioridad = 1f)
    {
        public float Turnos => Valor <= 0f ? float.MaxValue : Costo / (Valor * Prioridad);   // para ordenar
    }
    private readonly record struct AdaMedida(float Produccion, float Ciencia, float Comida, float Creditos, float Huelga, int Poblacion, float Crecimiento, float Contaminacion);

    private static int AdaIndice() => Array.FindIndex(SerializedData<AutoBuildQueue>.ToArray(), q => q.key == AdaClave);

    // MARK: - Enganche con el motor (Colony.GetBuildableFromAutoBuildQueue)

    private static readonly FieldInfo AdaContaminacion = typeof(Planet).GetField("pollution", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public)!;

    private static readonly FieldInfo AdaCola = typeof(Colony).GetField("productionQueue", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public)!;

    private static object? AdaElegir(object colonia)
    {
        if (colonia is not Colony col || AdaIndice() is var i && (i < 0 || col.buildKey != i) || col.Owner is not MajorCivilization) return null;
        // Con algo en la cola el motor solo pregunta si habría qué construir
        if (col.GetQueueLength() > 0) return col.GetTradeGoodsProject();
        var planeta = col.ColonizedPlanet;
        int guardada = planeta.Pollution;
        // En pleno turno el planeta todavía no absorbe lo suyo (Planet.OnTurn va después de Colony.OnTurn)
        bool enTurno = Backend.Core.Server.Get().GetState() == ServerState.Simulating;
        try
        {
            if (enTurno) AdaContaminacion.SetValue(planeta, Math.Max(0, guardada - planeta.GetPollutionAbsorption()));
            var elegido = AdaDecidir(col, AdaVerImperio((MajorCivilization)col.Owner)).Item;
            _adaPuestos[col.ID] = elegido.GetIdentifierAsString();
            return elegido;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[adaptive] {col.ColonizedPlanet?.Name}: {ex}");
            return null;   // sigue la lista de respaldo de la plantilla
        }
        finally
        {
            if (enTurno) { AdaContaminacion.SetValue(planeta, guardada); col.GetProductionPoints(); }
        }
    }

    private static AdaOpcion AdaDecidir(Colony col, AdaImperio imp)
    {
        // A punto de degradar el planeta: primero limpiar
        if (AdaLimpiezaUrgente(col) is { } limpiar) return limpiar;
        return AdaEnOrden(col, imp).FirstOrDefault() ?? AdaSinObra(col, imp);
    }

    private static List<AdaOpcion> AdaEnOrden(Colony col, AdaImperio imp) => AdaOrdenar(col, imp, AdaTodas(col, imp));

    /// Lo que construiría, en orden: lo que se paga a tiempo, las defensas que falten y lo que aporta algo aunque tarde en pagarse.
    /// Solo sin nada de eso vende o exporta, salvo que la tesorería esté por vaciarse: ahí ya no agrega mantención.
    private static List<AdaOpcion> AdaOrdenar(Colony col, AdaImperio imp, List<AdaOpcion> todas)
    {
        float limite = AdaLimite(col, imp);
        var rentables = AdaRentables(todas);
        var orden = rentables.Where(o => o.Espera == null && o.Turnos <= limite).ToList();
        if (imp.Creditos < 3f) orden.AddRange(todas.Where(o => o.Defensa && !orden.Contains(o)).OrderBy(o => o.Espera != null).ThenBy(o => o.Costo).ThenBy(o => o.Item.GetIdentifierAsString(), StringComparer.Ordinal).Select(AdaDefender));
        orden.AddRange(rentables.Where(o => !orden.Contains(o) && o.Espera == null && (imp.Quiebra ? o.Creditos >= 0f : !o.Defensa)).Select(o => o with { Nota = o.Nota ?? "Slow payback, but beats Trade Goods" }));
        return orden;
    }

    private static AdaOpcion AdaDefender(AdaOpcion o) => o with { Valor = 0f, Motivo = o.Espera ?? "No quick return left; building defenses", Gana = new() };

    /// Un edificio vale la pena si en el plazo rinde más que los créditos de Trade Goods por la misma producción.
    private static float AdaLimite(Colony col, AdaImperio imp) =>
        AdaPlazo / Math.Max(0.5f, imp.Creditos * Colony.TRADE_GOODS_FACTOR * (1f + (float)col.Owner.GetRacialPerkValue("perk_trade_goods_bonus")));

    private static AdaOpcion? AdaLimpiezaUrgente(Colony col)
    {
        int turnos = AdaDegrada(col);
        return !col.isAutoCleanup && turnos is >= 0 and < 14 && col.GetPollutionCleanupProject() is { } p
            ? new AdaOpcion(p, 0f, 0f, new(), $"Pollution degrades the biome in {AdaTurnos(turnos)}") : null;
    }

    /// Turnos hasta que la contaminación cambie el bioma (Planet.EvaluatePollutionOverrun), o -1 si no va a pasar.
    private static int AdaDegrada(Colony col)
    {
        var planet = col.ColonizedPlanet;
        if (planet.Biome.key is "biome_toxic" or "biome_gas_giant" or "biome_asteroid_field") return -1;
        int medio = Star.ORBITS_PER_STAR / 2;
        bool soloToxico = (planet.orbitIndex > medio || planet.Biome.innerOrbitDowngradeBiome?.key == "biome_toxic") && (planet.orbitIndex < medio || planet.Biome.outerOrbitDowngradeBiome?.key == "biome_toxic");
        if (soloToxico && col.HasStructure("structure_toxics_processor")) return -1;
        // Desde que se llena todavía quedan unos turnos
        if (planet.IsRunningInminentDegradationEvent()) return Math.Max(0, planet.DegradationEventTurnsRemaining);
        int llena = col.GetPollutionETAToDowngradeBiome();
        return llena < 0 ? -1 : llena + Planet.TURNS_TO_DEGRADE_BY_POLLUTION;
    }

    private static AdaOpcion AdaSinObra(Colony col, AdaImperio imp)
    {
        var exportar = col.GetExportProject();
        // Exportar ayuda a la capital del sistema; con poco dinero conviene más vender
        IBuildable p = imp.Creditos > 1.5f || exportar == null ? col.GetTradeGoodsProject() ?? exportar! : exportar;
        return new AdaOpcion(p, 0f, 0f, new(), imp.Creditos >= 3f ? "Credits are running out" : "Nothing useful left to build here");
    }

    // MARK: - El imperio

    /// Con explicando, sin contar lo que esa colonia ya construye: es lo que se está justificando.
    private static AdaImperio AdaVerImperio(MajorCivilization civ, Colony? explicando = null)
    {
        var u = civ.universe;
        var notas = new List<string>();

        // Dinero, contando lo que las colonias ya están construyendo: así no se lanzan todas a lo mismo
        float ingreso = civ.CalculateTotalIncome(), neto = ingreso + civ.CalculateTotalUpkeep(), mandoEnCamino = 0f;
        foreach (var c in civ.colonies)
        {
            if (c == explicando || c.CurrentProductionItem?.Buildable is not ColonyStructureType s) continue;
            var previo = c.structures.FirstOrDefault(s.IsUpgrade);
            float d(Func<ColonyStructureType, float> f) => f(s) - (previo == null ? 0f : f(previo));
            neto += d(x => x.creditIncomeBonus + x.workerIncomeBonus * c.Population - x.upkeep) + d(x => x.incomeMultiplierBonus) * c.Population * (float)civ.taxation;
            mandoEnCamino += d(x => x.fleetSupportBonus);
        }
        bool quiebra = ingreso + civ.CalculateTotalUpkeep() is < 0f and var real && civ.billionCredits < -real * 6f;
        float creditos = 1f;
        if (neto < 0f)
        {
            float quedan = Math.Max(0f, civ.billionCredits) / -neto;
            creditos = quedan < 10f ? 3f : quedan < 25f ? 2.3f : 1.6f;
            notas.Add($"Losing {-neto:0} credits per turn: income counts {(creditos >= 2f ? "far " : "")}more.");
        }
        else if (neto < ingreso * 0.1f && civ.billionCredits < ingreso * 3f) { creditos = 1.25f; notas.Add("Low net income; slightly prioritizing credits."); }
        else if (civ.billionCredits > ingreso * 3f || neto > ingreso * 0.4f && civ.billionCredits > ingreso)
        {
            // El dinero guardado no rinde: mientras más hay, más conviene convertirlo en edificios con mantención
            creditos = civ.billionCredits > ingreso * 25f ? 0.1f : civ.billionCredits > ingreso * 8f ? 0.3f : 0.5f;
            notas.Add("Healthy treasury: upkeep counts less.");
        }

        // Investigación frente a los rivales conocidos, con el puntaje que ya muestra Path to Victory
        float ciencia = 1f;
        if (!civ.research.HasAvailableTechnologies()) { ciencia = 0f; notas.Add("There is nothing left to research."); }
        else
        {
            var rivales = u.MajorCivilizations.Where(c => c.ID != civ.ID && c.IsAlive && civ.HasRelationshipWith(c)).ToList();
            float mio = civ.GetScore().GetScientificScore(), mejor = rivales.Count == 0 ? 0f : rivales.Max(c => c.GetScore().GetScientificScore());
            if (mio < mejor * 0.75f) { ciencia = 1.4f; notas.Add("Behind rivals in tech; prioritizing research."); }
            else if (mio < mejor) { ciencia = 1.15f; notas.Add("A rival leads in technology: research counts slightly more."); }
        }

        // Peligro por sistema: flotas a la vista y colonias enemigas conocidas a uno o dos saltos
        bool guerra = u.MajorCivilizations.Any(c => c.ID != civ.ID && c.IsAlive && civ.HasRelationshipWith(c) && civ.diplomacy.AtWarWith(c));
        var peligro = new Dictionary<Star, (float, string)>();
        void marcar(Star s, float nivel, string texto) { if (!peligro.TryGetValue(s, out var p) || p.Item1 < nivel) peligro[s] = (nivel, texto); }
        var estrellas = civ.colonies.Select(c => c.ColonizedPlanet.homeStar).ToHashSet();
        foreach (var a in NovAmenazas(u, civ))
        {
            if (u.GetObject(a.StarId) is not Star s) continue;
            if (a.Level < 3) marcar(s, 4f, a.Level == 1 ? "Enemy ships are in this system" : "An enemy fleet is on its way here");
            else foreach (var v in NovVecinas(s).Where(estrellas.Contains)) marcar(v, 2f, "Enemy ships are one jump away");
        }
        if (guerra)
        {
            var enemigas = u.stars.SelectMany(s => s.GetPlanets()).Where(p => civ.GetKnownPlanetData(p)?.ColonyData?.Owner is MajorCivilization o && o.ID != civ.ID && civ.diplomacy.AtWarWith(o)).Select(p => p.homeStar).ToHashSet();
            foreach (var s in estrellas)
            {
                var vecinas = NovVecinas(s).ToHashSet();
                if (enemigas.Contains(s) || vecinas.Any(enemigas.Contains)) marcar(s, 1.2f, "Enemy colonies are one jump away");
                else if (vecinas.Where(v => v.IsFullyExplored(civ)).SelectMany(NovVecinas).Any(enemigas.Contains)) marcar(s, 0.8f, "Enemy colonies are two jumps away");
            }
            notas.Add("At war: prioritizing Missile Bases, and all defenses near enemy fleets.");
        }
        float usado = -civ.CalculateTotalFleetSupportCost(), mando = civ.CalculateFleetSupport(addPerkBonus: true) + mandoEnCamino;
        bool mandoBajo = usado > mando * 0.9f;
        if (mandoBajo) notas.Add("Low command points: prioritizing fast orbital bases.");
        return new AdaImperio(creditos, ciencia, civ.colonies.Select(c => c.GetProductionPoints()).DefaultIfEmpty(0f).Max(), quiebra, usado, mando, mandoBajo, guerra, peligro, notas);
    }

    // MARK: - La colonia

    private static AdaMedida AdaMedir(Colony col)
    {
        float produccion = col.GetProductionPoints();   // recalcula autoCleanupPollution
        return new AdaMedida(produccion, col.GetResearchPoints(), col.GetFoodProduction(),
            (col.GetCreditOutput(true) * (1f - (col.IsBlockaded ? Colony.BLOCKADE_INCOME_HIT : 0f))) - col.GetUpkeepValue(), col.Population * (1f - col.Morale), col.MaxPopulation,
            1f / (col.GetTotalPopulationGrowthMultiplier() * Math.Max(0.1f, 1f - col.structures.Sum(s => s.foodCarryoverRatio))), Math.Max(0f, col.GetPollutionProduced(false) - col.ColonizedPlanet.GetPollutionAbsorption() - col.autoCleanupPollution));
    }

    /// Los que rinden algo, del que antes se paga al que más tarda.
    private static List<AdaOpcion> AdaRentables(List<AdaOpcion> todas) =>
        todas.Where(o => o.Valor > 0f).OrderBy(o => o.Turnos).ThenBy(o => o.Item.GetIdentifierAsString(), StringComparer.Ordinal).ToList();

    /// Edificios y terraformación posibles, con lo que vale cada uno.
    /// Con aunqueEsteEnCola entra también lo que ya se construye aquí: es para explicarlo, no para elegir.
    private static List<AdaOpcion> AdaTodas(Colony col, AdaImperio imp, bool aunqueEsteEnCola = false)
    {
        var antes = AdaMedir(col);
        var medidas = new List<(IBuildable B, AdaMedida Con, float ComidaBioma)>();
        var destinos = new List<((IBuildable B, AdaMedida Con, float ComidaBioma) M, AdaDestino D)>();
        int suelo() => ProductionGrid.GetPool(col.ColonizedPlanet, ProductionSquare.SquareType.Food, col.Owner);
        float casillas = Math.Max(1, ProductionGrid.GetSquareTypeTotal(col.ColonizedPlanet, ProductionSquare.SquareType.Food));
        (IBuildable, AdaMedida, float) medir(IBuildable b, ColonyStructureType? s, PlanetBiomeType? bioma)
        {
            var con = antes;
            int sueloAntes = suelo(), sueloCon = sueloAntes;   // con otro bioma cambia también la comida por casilla
            ColConEdificio(col, s, () => { con = AdaMedir(col); sueloCon = suelo(); }, bioma);
            return (b, con, (sueloCon - sueloAntes) / casillas * col.Farmers);
        }
        try
        {
            foreach (var s in col.GetAvailableStructures(aunqueEsteEnCola))
            {
                if (AdaExcluidos.Contains(s.key)) continue;
                medidas.Add(medir(s, s, AdaBiomaDe(col, s)));
            }
            foreach (var m in AdaCadena(col, aunqueEsteEnCola)) destinos.Add((medir(m.Primero, null, m.Bioma), m));
        }
        finally { col.GetProductionPoints(); }   // deja autoCleanupPollution como corresponde

        // Cuanto más queda por construir, más vale la producción: es lo que acelera todo lo demás
        float pendiente = medidas.Where(m => m.Con != antes).Sum(m => AdaCosto(col, m.B)) + destinos.Select(x => x.D.Primero).Distinct().Sum(p => AdaCosto(col, p));
        float pesoProduccion = Math.Clamp(0.7f + pendiente / Math.Max(1f, antes.Produccion) / 50f, 0.7f, 2f);
        var todas = medidas.Where(m => aunqueEsteEnCola || m.B is not ColonyStructureType s || !AdaVaEnOtra(col, s, imp))
            .Select(m => AdaValorar(col, imp, m.B, antes, m.Con, m.ComidaBioma, pesoProduccion))
            .ToList();
        // Terraformar se paga con el planeta al que lleva: el primer paso puede no rendir nada (un volcánico enfriado queda yermo)
        todas.AddRange(destinos.GroupBy(x => x.D.Primero).Select(g => g.Select(x =>
        {
            var o = AdaValorar(col, imp, x.M.B, antes, x.M.Con, x.M.ComidaBioma, pesoProduccion) with { Costo = x.D.Costo, Prioridad = AdaTerraformar };
            return x.D.Pasos > 1 && o.Valor > 0f ? o with { Nota = $"First of {x.D.Pasos} steps to {AdaPlaneta(x.D.Bioma)}" } : o;
        }).MinBy(o => o.Turnos)!));
        AdaCrisis(col, antes, todas);
        return todas;
    }

    /// Antes de la primera Star Base se arregla lo que la frena: el hambre y, si tardaría más de 10 turnos, la poca producción,
    /// con el edificio que hace llegar antes la base aunque se construya primero.
    private static void AdaCrisis(Colony col, AdaMedida antes, List<AdaOpcion> todas)
    {
        if (todas.Where(o => o.Base).OrderBy(o => o.Turnos).FirstOrDefault() is not { } primera) return;
        void adelantar(AdaOpcion? o, float turnos, string motivo)
        {
            if (o == null) return;
            float valor = o.Costo / Math.Max(0.01f, turnos);
            if (o.Valor < valor) todas[todas.IndexOf(o)] = o with { Valor = valor, Motivo = motivo };
        }
        if (col.TurnFoodDelta < 0f && col.GetFoodConsumption() > 0.01f)
            adelantar(todas.Where(o => !o.Base && o.Comida > 0f).OrderByDescending(o => Math.Min(o.Comida, -col.TurnFoodDelta) / o.Costo).FirstOrDefault(),
                primera.Turnos * 0.25f, "The colony is starving");
        float ritmo = Math.Max(0.5f, antes.Produccion), sola = primera.Costo / ritmo;
        if (sola <= 10f) return;
        float conAyuda(AdaOpcion o) => o.Costo / ritmo + primera.Costo / (ritmo + o.Produccion);
        adelantar(todas.Where(o => !o.Base && o.Produccion > 0f && conAyuda(o) < sola).OrderBy(conAyuda).FirstOrDefault(),
            primera.Turnos * 0.5f, "Needed first: production is too low for a Star Base");
    }

    private static float AdaCosto(Colony col, IBuildable b)
    {
        string id = b.GetIdentifierAsString();
        // GetProductionProgress da 0 para lo que está en la cola
        float hecho = col.GetProductionQueueItems().FirstOrDefault(q => q.Buildable.GetIdentifierAsString() == id)?.Item.GetCurrentProductionProgress(col) ?? col.GetProductionProgress(id);
        return Math.Max(1f, col.GetProductionCost(b) * (1f - Math.Clamp(hecho, 0f, 1f)));
    }

    private sealed record AdaDestino(ColonyProject Primero, PlanetBiomeType Bioma, float Costo, int Pasos);

    /// Los planetas a los que se puede llegar terraformando con lo que ya se conoce: el primer paso y lo que cuesta el camino más barato.
    private static List<AdaDestino> AdaCadena(Colony col, bool aunqueEsteEnCola)
    {
        var planet = col.ColonizedPlanet;
        int hechas = planet.terraformsPerformed;
        var listos = new Dictionary<string, AdaDestino>();
        var porVer = new List<AdaDestino>();
        void vecinos(AdaDestino? desde)
        {
            try
            {
                // La siguiente «Terraforming» cuesta más mientras más veces se terraformó
                if (desde != null) planet.terraformsPerformed = hechas + desde.Pasos;
                var proyectos = col.GetAvailableProjects(desde != null || aunqueEsteEnCola).Where(p => p.IsTerraformationProject()).ToList();
                foreach (var p in proyectos)
                    if (AdaBiomaDe(col, p) is { } b && b.key != planet.Biome.key)
                        porVer.Add(new AdaDestino(desde?.Primero ?? p, b, (desde?.Costo ?? 0f) + (desde == null ? AdaCosto(col, p) : col.GetProductionCost(p)), (desde?.Pasos ?? 0) + 1));
            }
            finally { planet.terraformsPerformed = hechas; }
        }
        string aqui = planet.Biome.key;
        vecinos(null);
        var directos = porVer.ToList();
        while (porVer.MinBy(d => d.Costo) is { } d)
        {
            porVer.Remove(d);
            if (d.Bioma.key == aqui || !listos.TryAdd(d.Bioma.key, d) || d.Pasos >= 6) continue;
            ColConEdificio(col, null, () => vecinos(d), d.Bioma);
        }
        return listos.Values.Concat(directos.Where(d => listos.GetValueOrDefault(d.Bioma.key) != d)).ToList();
    }

    /// Los edificios únicos del imperio van en una colonia que los termine pronto; los del sistema, donde más rinden.
    private static bool AdaVaEnOtra(Colony col, ColonyStructureType s, AdaImperio imp)
    {
        if (s.empireUnique) return s.requires == null && col.GetProductionPoints() < imp.ProduccionMayor * 0.5f;
        if (!s.systemUnique) return false;
        float propio(Colony c) => c.GetLocalProductionPoints() + c.GetResearchPoints() + c.Population;
        return col.ColonizedPlanet.homeStar.GetColonies(col.Owner).Any(c => c.ID != col.ID && c.Autobuild && c.buildKey == col.buildKey
            && propio(c) > propio(col) * 1.25f && c.MeetsStructureAvailabilityFilters(s) && c.IBuildableRequirementsMet(s));
    }

    private static PlanetBiomeType? AdaBiomaDe(Colony col, IBuildable b)
    {
        var planet = col.ColonizedPlanet;
        string clave = b switch
        {
            // Colony.OnStructureConstructionFinished
            ColonyStructureType { key: "structure_planetary_radiation_shield" or "structure_planetary_flux_shield" or "structure_planetary_barrier_shield" } when planet.Biome.key == "biome_radiated" => "biome_barren",
            ColonyStructureType { key: "structure_toxics_processor" } when planet.Biome.key == "biome_toxic" => "biome_barren",
            ColonyStructureType s => s.resultingBiome,
            ColonyProject p => p.resultingBiome,
            _ => string.Empty
        };
        return !string.IsNullOrEmpty(clave) ? SerializedData<PlanetBiomeType>.Get(clave) : b is ColonyProject ? planet.GetNextAvailableTerraformBiome() : null;
    }

    // MARK: - Cuánto vale

    private static AdaOpcion AdaValorar(Colony col, AdaImperio imp, IBuildable item, AdaMedida a, AdaMedida b, float comidaBioma, float pesoProduccion)
    {
        var s = item as ColonyStructureType;
        var previo = s == null ? null : col.structures.FirstOrDefault(s.IsUpgrade);
        float extra(Func<ColonyStructureType, float> f) => s == null ? 0f : f(s) - (previo == null ? 0f : f(previo));
        var gana = new List<(string, float)>();
        // Mejorar una base orbital tarda demasiado en una colonia chica: primero crece
        float costo = AdaCosto(col, item), obra = costo / Math.Max(0.5f, a.Produccion);
        static bool esBase(ColonyStructureType x) => x.CanDefend() && x.fleetSupportBonus > 0f;
        bool primera = s != null && esBase(s) && !col.structures.Any(esBase) && imp.Creditos < 3f;
        bool mejora = s != null && esBase(s) && !primera;
        string? espera = mejora && obra > AdaObraBase ? $"Takes {AdaTurnos(obra)} to build here" : null;
        string? motivo = null; float pesoMotivo = 0f, valor = 0f;
        void suma(float v, string? texto = null, string? razon = null)
        {
            valor += v;
            if (texto != null) gana.Add((texto, v));
            if (razon != null && v > pesoMotivo) { motivo = razon; pesoMotivo = v; }
        }

        int pob = Math.Max(1, col.Population), activos = Math.Max(1, col.Population - col.Strikers);
        float trabajo = pesoProduccion * a.Produccion + imp.Ciencia * a.Ciencia;
        float porTrabajador = Math.Max(1f, trabajo / Math.Max(1f, activos - col.Farmers));
        float porHabitante = Math.Max(1.5f, trabajo / pob + imp.Creditos * Math.Max(0f, col.GetCreditOutput(true)) / pob);
        float necesaria = Math.Max(1f, col.GetRequiredLifePoints()), comen = col.GetNonLithovorePopulationShare();
        float ritmo = Math.Max(0f, col.TurnFoodDelta * comen + col.GetLithovorePopulationLifePoints()) / necesaria;   // habitantes por turno
        float cupo = Math.Max(0, a.Poblacion - col.Population);
        // Lo que rinde por casilla o por habitante crece con la población que viene
        float futuroPob = 1f + Math.Min(1f, Math.Min(cupo, ritmo * AdaHorizonte) / pob / 2f);
        float futuro = extra(x => Math.Abs(x.productionTileBonus) + Math.Abs(x.researchTileBonus) + x.foodTileBonus) != 0f ? futuroPob : 1f;

        float dProduccion = b.Produccion - a.Produccion, dCiencia = b.Ciencia - a.Ciencia, dCreditos = b.Creditos - a.Creditos;
        suma(dProduccion * futuro * pesoProduccion, AdaCifra(dProduccion, "production"));
        suma(dCiencia * futuro * imp.Ciencia, AdaCifra(dCiencia, "research"));
        suma(dCreditos * imp.Creditos, AdaCifra(dCreditos, "credits"), dCreditos >= 1f && imp.Creditos > 1.5f ? "The empire needs income" : null);

        // Comida: primero que nadie pase hambre; después crecer o liberar granjeros, lo que rinda más
        float dComida = b.Comida - a.Comida + comidaBioma;
        if (dComida != 0f && col.GetFoodConsumption() > 0.01f)
        {
            float cubre = Math.Clamp(dComida, 0f, Math.Max(0f, -col.TurnFoodDelta)), resto = dComida - cubre;
            float porGranjero = col.Farmers > 0f ? Math.Max(1f, a.Comida / col.Farmers) : 0f;
            float libera = porGranjero > 0f ? Math.Min(col.Farmers, resto / porGranjero) * porTrabajador * 0.8f : 0f;
            float crece = Math.Min(cupo, resto * comen * AdaHorizonte / necesaria) * porHabitante * 0.5f;
            suma(cubre * porHabitante * 1.5f, null, "The colony is starving");
            suma(Math.Max(libera, crece), AdaCifra(dComida, "food"));
        }
        if (b.Crecimiento > a.Crecimiento * 1.001f && ritmo > 0f && cupo > 0f)
            suma(Math.Min(cupo, ritmo * (b.Crecimiento / a.Crecimiento - 1f) * AdaHorizonte) * porHabitante * 0.5f, $"+{(b.Crecimiento / a.Crecimiento - 1f) * 100f:0}% growth");
        int dPoblacion = b.Poblacion - a.Poblacion;
        if (dPoblacion != 0)
        {
            float llena = cupo <= 0f ? 0f : cupo / Math.Max(0.01f, ritmo);   // turnos hasta necesitar el espacio
            suma(dPoblacion * porHabitante * 0.7f * Math.Max(0f, 1f - llena / AdaHorizonte), AdaCifra(dPoblacion, "maximum population"));
        }
        // Huelga en fracciones de trabajador: el juego redondea, pero la próxima persona ya lo completa
        if (a.Huelga != b.Huelga)
            suma((a.Huelga - b.Huelga) * futuroPob * porTrabajador, AdaCifra((a.Huelga - b.Huelga) / pob * 100f, "morale"), col.Strikers > 0 ? "Workers are on strike" : null);
        if (s is { moraleMultiplierBonusSystem: > 0f })
            suma(col.ColonizedPlanet.homeStar.GetColonies(col.Owner).Where(c => c.ID != col.ID).Sum(c => Math.Min(c.Strikers, c.Population * extra(x => x.moraleMultiplierBonusSystem))) * porTrabajador);

        // Contaminación que nadie limpia: vale la producción que costaría limpiarla, y más si el planeta está por degradarse
        float dContaminacion = a.Contaminacion - b.Contaminacion;
        if (Math.Abs(dContaminacion) >= 0.5f)
        {
            int turnos = AdaDegrada(col);
            float urgencia = turnos < 0 ? 1f : turnos < 16 ? 4f : turnos < 30 ? 2f : 1f;
            suma(dContaminacion / Math.Max(0.1f, Math.Abs(Colony.CLEANUP_RATE)) * pesoProduccion * urgencia, dContaminacion > 0f ? AdaCifra(-dContaminacion, "pollution") : null,
                urgencia > 1f ? $"Pollution degrades the biome in {AdaTurnos(turnos)}" : null);
        }

        if (s != null) AdaValorarImperio(col, imp, s, a, pesoProduccion, extra, suma, espera != null);
        // La primera Star Base (o su versión mayor) tiene prioridad alta, sobren o no puntos de mando: vale como si se pagara en 12
        // turnos (AdaCrisis pone antes lo urgente), 4 con el enemigo cerca y 25 si tardaría más de 30 en construirse. A punto de quebrar no se agrega otra mantención
        void comoSiSePagaraEn(float plazo, string razon)
        {
            float minimo = costo / (plazo - costo * 1e-5f);   // entre dos que se pueden, la mayor
            if (valor < minimo) { valor = minimo; motivo = razon; gana.RemoveAll(g => g.Item2 < 0f); }
        }
        // Con poco mando las bases y sus mejoras van antes, donde se terminan pronto
        if (mejora && espera == null && imp.MandoBajo && imp.Creditos < 3f)
            comoSiSePagaraEn(imp.MandoUsado > imp.MandoTotal ? 5f : 10f, "Command points are running low");
        if (primera)
        {
            bool cerca = imp.Peligro.TryGetValue(col.ColonizedPlanet.homeStar, out var p) && p.Nivel >= 2f;
            float plazo = cerca ? 4f : obra > 30f ? 25f : imp.MandoUsado > imp.MandoTotal ? 8f : 12f;
            comoSiSePagaraEn(plazo, $"Every colony needs {(s!.key == "structure_star_base" ? "a Star Base" : "an orbital base")}");
        }
        else if (s?.key == "structure_missile_base" && imp.EnGuerra && imp.Creditos < 3f) comoSiSePagaraEn(20f, "At war; low-cost defense");
        return new AdaOpcion(item, valor, costo, gana, motivo, extra(AdaFuerza) > 0f, primera, dComida, dProduccion, dCreditos, espera);
    }

    private static float AdaFuerza(ColonyStructureType x) => x.CanDefend() ? x.cost : x.planetDefense > 0 || x.allowGroundDefense || x.key == "structure_artemis_system_net" ? x.cost * 0.4f : 0f;

    /// Defensa, mando, seguridad y lo demás que no se ve en las cifras de la colonia.
    private static void AdaValorarImperio(Colony col, AdaImperio imp, ColonyStructureType s, AdaMedida a, float pesoProduccion, Func<Func<ColonyStructureType, float>, float> extra, Action<float, string?, string?> suma, bool espera)
    {
        float valorColonia = pesoProduccion * a.Produccion + imp.Ciencia * a.Ciencia + imp.Creditos * Math.Max(0f, col.GetCreditOutput(true)) + col.Population * 0.5f;

        // Perder la colonia cuesta lo que daría por muchos turnos; cada defensa agrega menos que la anterior
        // Sin naves enemigas cerca solo cuentan las defensas baratas; las demás esperan a que no quede nada que se pague solo
        float agrega = extra(AdaFuerza);
        if (agrega > 0f && !espera && (s.key is "structure_star_base" or "structure_missile_base" || imp.Peligro.TryGetValue(col.ColonizedPlanet.homeStar, out var cerca) && cerca.Nivel >= 2f))
        {
            float hay = col.structures.Sum(AdaFuerza);
            static float proteccion(float f) => f / (f + 400f);
            var (nivel, texto) = imp.Peligro.TryGetValue(col.ColonizedPlanet.homeStar, out var p) ? p : (imp.EnGuerra ? 0.45f : 0.25f, null!);
            suma(nivel * valorColonia * 0.8f * (proteccion(hay + agrega) - proteccion(hay)), "stronger defenses", texto);
        }

        float mando = extra(x => x.fleetSupportBonus);
        if (mando > 0f && !espera)
        {
            float falta = imp.MandoUsado - imp.MandoTotal;
            suma(Math.Clamp(falta, 0f, mando) * ShipBlueprint.SHIP_COMMAND_POINT_FACTOR * imp.Creditos + mando * 0.4f * Math.Clamp((imp.MandoUsado / Math.Max(1f, imp.MandoTotal) - 0.5f) * 2f, 0f, 1f),
                $"+{mando:0} command points", falta > 0f ? "The fleet is over its command limit" : null);
        }
        suma(extra(x => x.fleetSupportCostReduction) * imp.MandoUsado * (imp.MandoUsado > imp.MandoTotal ? ShipBlueprint.SHIP_COMMAND_POINT_FACTOR * imp.Creditos : 0.4f), null, null);

        float seguridad = extra(x => x.securityBonus) * col.Population + extra(x => x.systemSecurityBonus) * col.ColonizedPlanet.homeStar.GetColonies(col.Owner).Sum(c => c.Population)
            + extra(x => x.empireSecurityBonus) * col.Owner.colonies.Sum(c => c.Population);
        if (seguridad > 0f) suma(seguridad / Math.Max(1, col.Population) * valorColonia * 0.03f, "better security", null);
        if (s.key == "structure_spy_center") suma(5f, "trains spies", null);
        if (s.spyTrainingTimeModifier < 1f) suma(3f, "faster spy training", null);

        // Naves y compras las decide el jugador: pesan sobre todo donde hay producción para construirlas
        float astillero = a.Produccion >= imp.ProduccionMayor * 0.6f ? 0.25f : 0.05f;
        if (extra(x => x.shipCostModifier) is < 0f and var naves) suma(-naves * a.Produccion * pesoProduccion * astillero, "cheaper ships", null);
        if (extra(x => x.buyoutCostModifier) is < 0f and var compras) suma(-compras * a.Produccion * 0.2f, "cheaper purchases", null);
        if (s.totalEmpireMultiplierBonus > 0f)
        {
            float d = extra(x => x.totalEmpireMultiplierBonus) * col.Owner.CalculateRawIncome();
            suma(d * imp.Creditos, AdaCifra(d, "credits across the empire"), null);
        }
        if (s.assimilationRateModifier > 0f)
        {
            int sinAsimilar = col.Citizens.Count(c => c.Loyalty != col.Owner);
            suma(sinAsimilar * Citizen.UNASSIMILATED_CITIZEN_COST * imp.Creditos * s.assimilationRateModifier, "faster assimilation", null);
        }
        if (s.key == "structure_capitol") suma(valorColonia, "a new capital", "The empire has no capital");
        // Interplanetary Administration: recibe lo que exportan las colonias del sistema y reparte la comida
        if (s.key == "structure_interplanetary_administration")
            suma(col.ColonizedPlanet.homeStar.GetColonies(col.Owner).Where(c => c.ID != col.ID).Sum(c => c.GetLocalProductionPoints()) * 0.2f, "shares production and food across the system", null);
    }

    // MARK: - Textos

    private static string? AdaCifra(float n, string que) => Math.Abs(n) < 0.5f ? null : $"{(n > 0f ? "+" : "−")}{Math.Abs(MathF.Round(n)).ToString("0", CultureInfo.InvariantCulture)} {que}";
    private static string AdaTurnos(float n) => (int)MathF.Ceiling(n) is var t && t <= 1 ? "1 turn" : $"{t} turns";

    private static string AdaGanancias(AdaOpcion o) =>
        string.Join(", ", o.Gana.OrderByDescending(g => Math.Abs(g.Peso)).Take(3).OrderByDescending(g => g.Peso).Select(g => g.Texto));

    private static string AdaExplicar(AdaOpcion o)
    {
        var partes = new List<string>();
        if (o.Nota != null) partes.Add(o.Nota);
        if (o.Motivo != null) partes.Add(o.Motivo);
        if (AdaGanancias(o) is { Length: > 0 } t) partes.Add(char.ToUpperInvariant(t[0]) + t[1..]);
        if (o.Motivo == null && o.Valor > 0f) partes.Add($"Pays back in {AdaTurnos(Math.Max(1f, o.Costo / o.Valor))}");
        return string.Join(". ", partes) + ".";
    }

    private static string AdaPlaneta(PlanetBiomeType b) => LocalizeOrRaw(b.name) is var n && "AEIOU".Contains(n[0]) ? $"an {n} planet" : $"a {n} planet";

    private static string AdaPorQueNo(AdaOpcion o, AdaImperio imp) =>
        o.Espera ?? (o.Valor > 0f || o.Defensa ? imp.Creditos >= 3f ? "On hold until credits recover" : "Deferred"
            : o.Gana.Any(g => g.Peso > 0f) ? $"Not worth its upkeep here ({AdaGanancias(o)})" : "No benefit to this colony now");

    /// Lo que se puede construir aquí y Adaptive deja fuera, con el motivo.
    private static List<(IBuildable Item, string Motivo)> AdaDescartados(Colony col, AdaImperio imp, List<AdaOpcion> todas, List<AdaOpcion> orden)
    {
        var estan = orden.Select(o => o.Item).ToHashSet();
        var res = todas.Where(o => !estan.Contains(o.Item)).Select(o => (o.Item, AdaPorQueNo(o, imp))).ToList();
        foreach (var s in col.GetAvailableStructures().Where(s => !todas.Any(o => ReferenceEquals(o.Item, s))))
            res.Add((s, AdaExcluidos.Contains(s.key) ? "Must be built manually"
                : s.empireUnique ? "One per empire: better in a more productive colony" : "One per system: another colony here gains more"));
        return res;
    }

    /// Por qué conviene lo que se construye ahora, o null si no aplica. Se calcula al mirar: no se guarda en la partida.
    private static string? AdaMotivoActual(Colony col)
    {
        if (!col.Autobuild || AdaIndice() is var i && (i < 0 || col.buildKey != i) || col.GetCurrentProductionBuildable() is not { } b || col.Owner is not MajorCivilization civ) return null;
        try
        {
            var imp = AdaVerImperio(civ, col);
            if (b is ColonyProject { key: "colonyproject_export" or "colonyproject_trade_goods" })
                return AdaDecidir(col, imp).Item is ColonyProject { key: "colonyproject_export" or "colonyproject_trade_goods" } ? (imp.Creditos >= 3f ? "Credits are running out: raising funds first." : "Autobuild: nothing useful left to build here.") : null;
            if (b is ColonyProject { key: "colonyproject_pollution_cleanup" }) return "Cleaning up pollution before the biome degrades.";
            if (b is not (ColonyStructureType or ColonyProject)) return null;
            if (AdaTodas(col, imp, true).FirstOrDefault(x => x.Item.GetIdentifierAsString() == b.GetIdentifierAsString()) is not { } o) return null;
            if (AdaOrdenar(col, imp, new() { o }).FirstOrDefault() is { } va) return AdaExplicar(va);
            // Lo que eligió el jugador no se discute
            return _adaPuestos.GetValueOrDefault(col.ID) == b.GetIdentifierAsString() ? $"{AdaPorQueNo(o, imp)}, but it is already under way." : null;
        }
        catch (Exception ex) { Console.Error.WriteLine($"[adaptive] {ex.Message}"); return null; }
    }

    // MARK: - Plantilla en Colony y Empire

    /// En vez de una lista fija: lo que pesa hoy en el imperio y lo que esta colonia construiría, en orden.
    private static (List<string> Notas, List<ColPlantillaItemDto> Items, List<ColPlantillaItemDto> Descartados) AdaPlantilla(Colony col, string shipFolder)
    {
        var imp = AdaVerImperio((MajorCivilization)col.Owner);
        var todas = AdaTodas(col, imp);
        var orden = AdaOrdenar(col, imp, todas);
        ColPlantillaItemDto fila(IBuildable b, string nota) => new(LocalizeOrRaw(b.GetName()), b.GetIcon(shipFolder, "holographic") ?? string.Empty, false, nota);
        var items = orden.Take(12).Select(o => fila(o.Item, AdaExplicar(o))).ToList();
        if (items.Count == 0 || AdaLimpiezaUrgente(col) != null)
        {
            var o = AdaDecidir(col, imp);
            items.Insert(0, fila(o.Item, AdaExplicar(o)));
        }
        return (imp.Notas, items, AdaDescartados(col, imp, todas, orden).Select(d => fila(d.Item, d.Motivo + ".")).ToList());
    }

    /// La misma plantilla en todas las colonias; no enciende ni apaga el autobuild de ninguna.
    private F3EmpireOverview AdaTodasLasColonias(int buildKey)
    {
        var server = RequireServer();
        foreach (var col in AdaColonias(RequireLocalCiv()).Where(c => c.buildKey != buildKey).ToList())
            server.RunAndBroadcast(new ActionSetColonyBuildKey(col, buildKey) { senderPlayerID = _localPlayerId });
        DrainNetworkPackets();
        return F3GetEmpireOverview();
    }

    // MARK: - Cambiar de idea

    /// Lo último que Adaptive puso en cada colonia. Lo que eligió el jugador no está aquí y no se toca. Va en el .moomac.json.
    private static readonly Dictionary<int, string> _adaPuestos = new();

    /// Al cerrar el turno: si hay algo claramente mejor que lo que Adaptive empezó, cambia. El avance queda guardado.
    private static void AdaReconsiderar(MajorCivilization civ)
    {
        int i = AdaIndice();
        if (i < 0) return;
        foreach (var col in AdaColonias(civ).Where(c => c.Autobuild && c.buildKey == i && !c.IsInRevolt && c.GetQueueLength() == 1).ToList())
        {
            try
            {
                var ahora = col.CurrentProductionItem;
                string id = ahora.Buildable.GetIdentifierAsString();
                float avance = ahora.Item.GetCurrentProductionProgress(col);
                if (_adaPuestos.GetValueOrDefault(col.ID) != id || ColaComprado?.GetValue(col) is true || avance <= 0f || ahora.Buildable is ColonyProject cp && !cp.IsTerraformationProject()) continue;
                if (col.GetProductionCost(ahora.Buildable) * (1f - avance) <= col.GetProductionPoints() * 2f) continue;   // está por terminar
                var imp = AdaVerImperio(civ, col);
                var orden = AdaOrdenar(col, imp, AdaTodas(col, imp, true));
                if (AdaLimpiezaUrgente(col) == null)
                {
                    // Solo por algo claramente mejor: que se pague pronto y en la mitad que lo de ahora
                    // y que Govern pueda elegirlo: no lo que le toca a otra colonia
                    if (orden.FirstOrDefault(o => o.Item is not ColonyStructureType s || !AdaVaEnOtra(col, s, imp)) is not { Turnos: <= 25f } mejor || mejor.Item.GetIdentifierAsString() == id) continue;
                    if (orden.FirstOrDefault(o => o.Item.GetIdentifierAsString() == id) is { } actual && mejor.Turnos * 2f >= actual.Turnos) continue;
                }
                // Sin CancelProduction, que avisaría «colony is idle»
                ((List<ProductionQueueItem>)AdaCola.GetValue(col)!).RemoveAt(0);
                col.Govern();
            }
            catch (Exception ex) { Console.Error.WriteLine($"[adaptive] {col.ColonizedPlanet?.Name}: {ex}"); }
        }
    }

    // MARK: - Colonias nuevas y mod desactivado

    private Universe? _adaUniverso;
    private readonly HashSet<int> _adaVistas = new();

    /// Una colonia nueva sigue a la capital si esta usa Adaptive.
    private void AdaColoniasNuevas(MajorCivilization civ)
    {
        int i = AdaIndice();
        if (i < 0) return;
        AdaEncenderLimpieza(civ);
        bool primera = _adaUniverso != civ.universe;
        if (primera) { _adaUniverso = civ.universe; _adaVistas.Clear(); }
        foreach (var c in AdaColonias(civ))
            if (_adaVistas.Add(c.ID) && !primera && c.buildKey == 0 && civ.CapitalColony is { } cap && cap != c && cap.buildKey == i) c.buildKey = i;
    }

    /// Colonias a las que ya se les encendió la limpieza automática: si el jugador la apaga en una, queda apagada. Va en el .moomac.json.
    private readonly HashSet<int> _adaLimpias = new();
    private Universe? _adaLimpiasDe;

    /// Con el mod activo, la limpieza automática parte encendida en todas las colonias del jugador, las que ya tenía y las nuevas.
    private void AdaEncenderLimpieza(MajorCivilization civ)
    {
        if (!ReferenceEquals(_adaLimpiasDe, civ.universe)) { _adaLimpiasDe = civ.universe; _adaLimpias.Clear(); }
        foreach (var c in AdaColonias(civ))
            if (_adaLimpias.Add(c.ID) && !c.isAutoCleanup) { c.isAutoCleanup = true; c.GetProductionPoints(); }
    }

    /// Al cargar: una plantilla que ya no existe (el mod está desactivado) dejaría la colonia sin construir nada. Vuelve a la de siempre.
    private static void AdaReponerPlantillas(Universe u)
    {
        int hay = SerializedData<AutoBuildQueue>.ToArray().Length;
        foreach (var c in u.stars.SelectMany(s => s.GetPlanets()).Select(p => p.Colony)) if (c != null && c.buildKey >= hay) c.buildKey = 0;
    }

    /// Todas las suyas: Civilization.colonies deja fuera las que están en revuelta.
    private static IEnumerable<Colony> AdaColonias(Civilization civ) =>
        civ.universe.stars.SelectMany(s => s.GetPlanets()).Select(p => p.Colony).Where(c => c != null && c.Owner.ID == civ.ID)!;

    /// Las colonias guardan el número de su plantilla: Adaptive va siempre al final, cualquiera sea el orden de los mods, para no correr las demás.
    private static void AdaAlFinal()
    {
        var tabla = (Dictionary<string, AutoBuildQueue>)typeof(SerializedData<AutoBuildQueue>).GetField("hashTable", BindingFlags.Static | BindingFlags.NonPublic)!.GetValue(null)!;
        if (!tabla.TryGetValue(AdaClave, out var ada)) return;
        var otras = tabla.Where(p => p.Key != AdaClave).ToList();
        tabla.Clear();   // quitar y agregar reutilizaría el lugar que deja
        foreach (var (k, v) in otras) tabla.Add(k, v);
        tabla.Add(AdaClave, ada);
    }
}
