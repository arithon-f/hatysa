using System.Globalization;
using System.Reflection;
using Backend.Civilizations;
using Backend.Core;
using Backend.Galaxy;
using Backend.Settlements;

namespace MooServer;

/// Rival que se acerca a una condición de victoria. Kind: economic, scientific, diplomatic, excellence, antaran.
/// Urgent: gana en pocos turnos si nadie lo impide (Turns, null si no se sabe). New: cruzó un escalón en el último turno;
/// Popup: además abre su ventana. Title, Detail y Counter van listos para mostrar; Value es el resumen de la fila.
public sealed record AmenazaVictoriaDto(string Id, string Kind, int CivId, string Name, string ColorHex, string RaceAssetFolder, string LogoPath,
    bool Urgent, bool New, bool Popup, int? Turns, string Title, string Value, string Detail, string Counter, int? StarId = null, string? StarName = null);

// Avisos de que otro imperio está por ganar. El motor solo deja una fila más entre las novedades (notification_path_to_…):
// aquí se calculan de nuevo con cada instantánea, así desaparecen apenas el jugador los frena.
public sealed partial class GameSession
{
    private const double AvVentanaPuntaje = 50, AvPorGanar = 10, AvCompraGrande = 0.05;

    /// Escalón de cada amenaza y acciones de cada imperio al pulsar NEXT TURN; sin base (partida recién cargada) nada es nuevo.
    private (Universe U, int Turn, Dictionary<string, int> Escalones, Dictionary<int, int> Acciones)? _avBase;

    private void AvAlIniciarTurno(Universe u, MajorCivilization civ)
    {
        _avBase = (u, u.turn, AvCalcular(u, civ, null).ToDictionary(x => x.Clave, x => x.Escalon),
            u.LiveMajorCivs.ToDictionary(c => c.ID, c => BolsaDe(u, c)?.gmfShares ?? 0));
    }

    private List<AmenazaVictoriaDto> AvAmenazas(Universe u, MajorCivilization civ)
    {
        try
        {
            var antes = _avBase is { } b && ReferenceEquals(b.U, u) && u.turn > b.Turn ? _avBase : null;
            if (antes != null) AvForzar(u, civ);
            return AvCalcular(u, civ, antes?.Acciones).Select(x =>
            {
                bool nueva = antes is { } a && (x.Escalon > a.Escalones.GetValueOrDefault(x.Clave) || x.Compra);
                return x.Dto with { Id = $"{x.Clave}:{x.Escalon}:{u.turn}", New = nueva, Popup = nueva && x.Dto.Urgent };
            }).OrderByDescending(d => d.Urgent).ThenBy(d => d.Turns ?? int.MaxValue).ToList();
        }
        catch (Exception ex) { Console.Error.WriteLine($"[amenaza de victoria] {ex.Message}"); return new(); }
    }

    private List<(string Clave, int Escalon, bool Compra, AmenazaVictoriaDto Dto)> AvCalcular(Universe u, MajorCivilization civ, Dictionary<int, int>? accionesAntes)
    {
        var res = new List<(string, int, bool, AmenazaVictoriaDto)>();
        if (!civ.IsAlive) return res;
        var vivos = u.LiveMajorCivs.ToList();
        var rivales = vivos.Where(c => c.ID != civ.ID).ToList();

        void Agregar(string tipo, MajorCivilization c, int escalon, bool urgente, int? turnos, string titulo, string valor, string detalle, string freno,
            Star? star = null, bool compra = false)
        {
            bool conocida = civ.HasRelationshipWith(c);
            string carpeta = conocida ? ResolveRaceAssetFolder(c.race) : "UNKNOWN";
            string quien = conocida ? $"The {LocalizeOrRaw(c.Name)}" : "An unknown empire";
            res.Add(($"{tipo}:{c.ID}", escalon, compra, new AmenazaVictoriaDto("", tipo, c.ID, conocida ? LocalizeOrRaw(c.Name) : ImperioDesconocido,
                conocida ? RaceColorHex(c.race) : ColorDesconocido, carpeta, $"assets/races/{carpeta}/logo.png", urgente, false, false, turnos,
                titulo.Replace("{0}", quien), valor, detalle, freno, star?.ID, star == null ? null : LocalizeOrRaw(star.Name))));
        }
        static string Pct(double x) => (x * 100).ToString("0", CultureInfo.InvariantCulture) + "%";
        static string Turnos(int t) => t == 1 ? "1 turn" : $"{t} turns";

        // Económica: hay que mantener la parte necesaria del GDP y de las acciones GDP_ACCOMPLISHED_TURNS turnos seguidos
        if (u.isISEActive && u.IsVictoryConditionActive(Universe.VictoryType.Economic))
        {
            double meta = InterstellarStockExchange.GetSharesToWin(vivos.Count), totalAcciones = u.GetGSMTotalShares();
            foreach (var c in rivales)
            {
                var bolsa = BolsaDe(u, c);
                int propias = bolsa?.gmfShares ?? 0;
                double acciones = totalAcciones > 0 ? propias / totalAcciones : 0;
                bool cuenta = bolsa != null && BolsaCuenta(u, c, bolsa);
                // Compradas de verdad: la parte también sube sola cuando cae otro accionista
                int compradas = accionesAntes == null ? 0 : propias - accionesAntes.GetValueOrDefault(c.ID);
                bool compra = compradas >= 3 && compradas >= totalAcciones * AvCompraGrande;
                int escalon = acciones >= meta ? 3 : acciones >= meta * 0.75 ? 2 : acciones >= meta / 2 ? 1 : 0;
                if (!cuenta && escalon == 0 && !compra) continue;
                double gdp = AvGdp(u, c);
                string tiene = $"They hold {Pct(acciones)} of all shares and {Pct(gdp)} of the galaxy's GDP.";
                const string Freno = "Buy shares on the stock exchange, or take their colonies to cut their GDP.";
                if (cuenta)
                {
                    int faltan = Math.Max(1, InterstellarStockExchange.GDP_ACCOMPLISHED_TURNS - (u.turn - bolsa!.economicVictoryAccomplishedTurn) + 1);   // como stock_get
                    Agregar("economic", c, faltan <= 3 ? 5 : 4, true, faltan, "{0} will win in " + Turnos(faltan), $"wins in {Turnos(faltan)}",
                        $"{tiene} An economic victory takes {Pct(meta)} of both.", $"{Freno} Falling below {Pct(meta)} of either one stops the countdown.");
                    continue;
                }
                if (gdp < meta / 2) continue;   // sin economía detrás, las acciones solas no ganan
                Agregar("economic", c, escalon, false, null, compra ? "{0} bought a lot of shares" : escalon == 3 ? "{0}: enough shares for an economic victory" : "{0}: closing in on an economic victory",
                    $"{Pct(acciones)} of shares, needs {Pct(meta)}", $"{tiene} An economic victory takes {Pct(meta)} of both.", Freno, compra: compra);
            }
        }

        // Científica: tres estructuras en orden; la tercera gana al terminarse (Colony.OnStructureConstructionFinished)
        if (u.IsVictoryConditionActive(Universe.VictoryType.Scientific))
            foreach (var c in rivales)
            {
                const string Clave = "structure_scientific_victory_";
                string Nombre(int i) => LocalizeOrRaw(SerializedData<ColonyStructureType>.Get(Clave + i).GetName());
                int hechas = c.HasBuiltStructure(Clave + 2) ? 2 : c.HasBuiltStructure(Clave + 1) ? 1 : 0;
                var obra = c.colonies.FirstOrDefault(x => !x.IsInRevolt && x.GetCurrentProductionBuildable()?.GetIdentifierAsString() == Clave + 3);
                if (obra != null)
                {
                    int faltan = obra.GetCurrentProductionETA();
                    string lugar = LocalizeOrRaw(obra.ColonizedPlanet.Name);
                    bool sabe = faltan > 0;   // 0 = la colonia no produce nada
                    bool urgente = sabe && faltan <= AvPorGanar;
                    Agregar("scientific", c, urgente ? faltan <= 3 ? 5 : 4 : 3, urgente, sabe ? faltan : null,
                        urgente ? "{0} will win in " + Turnos(faltan) : "{0}: building the last structure for a technological victory", sabe ? $"wins in {Turnos(faltan)}" : "last structure",
                        $"They are building the {Nombre(3)} on {lugar}, the last structure they need for a technological victory.", $"Take or destroy their colony on {lugar} before it is finished.",
                        civ.ExploredStars.Contains(obra.ColonizedPlanet.homeStar) ? obra.ColonizedPlanet.homeStar : null);
                }
                else if (hechas > 0)
                    Agregar("scientific", c, hechas, false, null, "{0}: closing in on a technological victory", $"{hechas} of 3 structures",
                        $"They finished the {Nombre(hechas)}. The {Nombre(3)} wins them the game.", "Take or destroy the colony that builds the next one.");
            }

        // Consejo: solo sus propios votos y los de los independientes que protege; un aliado puede sumar más
        if (u.IsVictoryConditionActive(Universe.VictoryType.Diplomatic) && u.galacticCouncil is { } consejo)
        {
            int necesarios = consejo.VotesNeededToWin();
            int faltanVoto = VicTurnosAlVoto(u);
            int? faltan = faltanVoto < 0 ? null : faltanVoto;
            var candidatos = consejo.GetCandidates();
            if (necesarios > 0)
                foreach (var c in rivales.Where(c => candidatos?.Contains(c) == true))
                {
                    int votos = consejo.GetMemberVotes(c) + u.IndependentCivilizations.Where(i => i.IsAlive && i.GetProtector() == c).Sum(consejo.GetMemberVotes);
                    if (votos < necesarios * 0.75) continue;
                    bool gana = votos >= necesarios, urgente = gana && faltan <= AvPorGanar;
                    string cuando = faltan is { } f ? $" The next vote is in {Turnos(f)}." : "";
                    Agregar("diplomatic", c, urgente ? faltan <= 3 ? 4 : 3 : gana ? 2 : 1, urgente, urgente ? faltan : null,
                        urgente ? "{0} will win the council vote in " + Turnos(faltan!.Value) : gana ? "{0}: enough votes to win the council" : "{0}: closing in on a diplomatic victory",
                        urgente ? $"wins in {Turnos(faltan!.Value)}" : $"{NovNum(votos)} of {NovNum(necesarios)} votes",
                        $"They have {NovNum(votos)} votes of their own and need {NovNum(necesarios)}.{cuando}",
                        "Votes depend on population. Take their colonies or grow yours.");
                }
        }

        // Puntaje: gana el primero al llegar al último turno (Universe.CheckExcellenceCondition)
        int quedan = Math.Max(1, u.ExcellenceVictoryTurnLimit - u.turn);
        if (quedan <= AvVentanaPuntaje && u.IsVictoryConditionActive(Universe.VictoryType.Excellence))
        {
            var primero = vivos.MaxBy(c => c.GetScore().GetTotalScore());
            if (primero != null && primero.ID != civ.ID)
            {
                bool urgente = quedan <= AvPorGanar;
                Agregar("excellence", primero, quedan <= 3 ? 4 : urgente ? 3 : quedan <= 25 ? 2 : 1, urgente, quedan,
                    urgente ? "{0} will win in " + Turnos(quedan) : "{0}: ahead on score, " + Turnos(quedan) + " to go", $"wins in {Turnos(quedan)}",
                    $"The game ends in {Turnos(quedan)} and the highest score wins. They have {NovNum(primero.GetScore().GetTotalScore())}, you have {NovNum(civ.GetScore().GetTotalScore())}.",
                    "Colonies, population, fleets and research all add to your score.");
            }
        }

        // Antares: con las reliquias y el portal solo falta vencer en Antares; no hay cuenta regresiva que mostrar
        if (u.IsVictoryConditionActive(Universe.VictoryType.Antarans))
            foreach (var c in rivales)
            {
                var puntos = c.GetScore();
                bool portal = puntos.antaranPortalProgress >= 1f, reliquias = puntos.antaranRelicProgress >= AntaranCivilization.RELICS_TO_BE_RESEARCHED;
                if (!portal && !reliquias) continue;
                Agregar("antaran", c, portal ? 2 : 1, false, null, portal ? "{0} can attack Antares" : "{0}: ready to build a portal to Antares", portal ? "portal open" : "relics studied",
                    portal ? "Their portal to Antares is open. If their fleet destroys the Antaran homeworld, they win." : "They finished studying the Antaran relics. With a portal, their fleets can attack Antares and win.",
                    portal ? "Take or destroy the colony that has the portal." : "Take or destroy the colony that builds the portal.");
            }
        return res;
    }

    /// Parte del GDP de la galaxia. Se calcula una vez por turno y cada vez que una colonia cambia de dueño: recorre todas las
    /// colonias, y Colony.GetProductionPoints reescribe su limpieza automática, así que no se pide con cada instantánea.
    private double AvGdp(Universe u, MajorCivilization c)
    {
        var clave = (u.turn, string.Join(",", u.LiveMajorCivs.Select(x => $"{x.ID}:{x.colonies.Count}")));
        if (_avGdp is not { } g || !ReferenceEquals(g.U, u) || g.Clave != clave)
        {
            var gdp = u.LiveMajorCivs.ToDictionary(x => x.ID, x => (double)(BolsaDe(u, x)?.GetGDP() ?? 0));
            g = (u, clave, gdp, Math.Max(1e-6, gdp.Values.Sum()));
            _avGdp = g;
        }
        return g.Gdp.GetValueOrDefault(c.ID) / g.Total;
    }
    private (Universe U, (int, string) Clave, Dictionary<int, double> Gdp, double Total)? _avGdp;

    /// La cuenta económica sigue en pie. El motor la corta recién al cerrar el turno (CheckEconomicVictoryAccomplishment): vender o
    /// comprar acciones, o tomar colonias, la termina antes. El margen es por el GDP, que varía un poco dentro del turno.
    private bool BolsaCuenta(Universe u, MajorCivilization c, InterstellarStockExchange bolsa)
    {
        if (bolsa.economicVictoryAccomplishedTurn <= 0) return false;
        double meta = InterstellarStockExchange.GetSharesToWin(u.LiveMajorCivs.Count()), total = u.GetGSMTotalShares();
        return total > 0 && bolsa.gmfShares / total >= meta - 1e-6 && AvGdp(u, c) >= meta * 0.97;
    }

    /// Solo pruebas (MOO_FORZAR_AMENAZA=ciencia,obra,consejo,puntaje,compra): terminado el primer turno pone al rival más fuerte en esa situación (antes no: el motor desguaza lo que el rival no puede construir).
    private void AvForzar(Universe u, MajorCivilization civ)
    {
        if (_avForzado || Environment.GetEnvironmentVariable("MOO_FORZAR_AMENAZA") is not { Length: > 0 } lista) return;
        _avForzado = true;
        var rival = u.LiveMajorCivs.Where(c => c.ID != civ.ID).MaxBy(c => c.GetScore().GetTotalScore())!;
        var colonia = rival.colonies.MaxBy(c => c.Population)!;
        foreach (string que in lista.Split(','))
            switch (que)
            {
                case "ciencia":
                case "obra":
                    u.EnableVictoryCondition(Universe.VictoryType.Scientific);
                    colonia.AddStructure(SerializedData<ColonyStructureType>.Get("structure_scientific_victory_2"));
                    if (que == "ciencia") break;
                    ((List<ProductionQueueItem>)typeof(Colony).GetField("productionQueue", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(colonia)!)
                        .Insert(0, new ProductionQueueItem(new QueueItem(SerializedData<ColonyStructureType>.Get("structure_scientific_victory_3")), u));
                    break;
                case "consejo": u.galacticCouncil.councilMembers.RemoveAll(c => c is not MajorCivilization || c.ID == civ.ID); break;
                case "puntaje": u.ExcellenceVictoryTurnLimit = u.turn + 9; break;
                case "compra": u.interstellarStockExchanges[rival.ID].gmfShares += (int)(u.GetGSMTotalShares() * 0.3f) + 5; break;
            }
    }
    private bool _avForzado;
}
