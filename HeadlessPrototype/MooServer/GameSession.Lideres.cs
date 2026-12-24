using System.Globalization;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Galaxy;
using Backend.Leaders;
using Backend.Settlements;

namespace MooServer;

// Pantalla de Líderes (SWFLeaders, SWFLeaderPopup, SWFLeaderColonySelectionPopup, SWFLeaderShipSelectionPopup).
// Despacha todas las acciones reales del motor: ActionLeaderBase (Hire/Dismiss/Hold),
// ActionLeaderAssign (asignar/quitar) y ActionLeaderBonusLevelUp (subir habilidad).

public sealed record LeaderBonusDto(
    int Index,
    string Key,
    string Name,
    string Icon,
    string ColorHex,
    int CurrentLevel,
    float Value,
    string FormattedValue,
    string Tooltip,
    bool IsApplicable,
    bool CanUpgrade,
    float NextValue,
    string NextFormattedValue,
    float NextSalary);

public sealed record LeaderDto(
    int Id,
    string Name,
    string Title,
    string Lore,
    string PortraitPath,
    string RaceName,
    string Disposition,
    /// "colony" | "ship"
    string PostType,
    int Level,
    int MaxLevel,
    float Experience,
    int CurrentRankMinXp,
    int NextRankMinXp,
    float LevelProgress,
    string RankName,
    string RankIcon,
    bool Hired,
    bool OnHold,
    bool IsContacted,
    int TurnsLeftToLeave,
    float Cost,
    float Salary,
    int BonusPoints,
    List<LeaderBonusDto> Bonuses,
    bool HasAssignment,
    bool IsTravelling,
    int TurnsToArrive,
    /// "hire" | "colony" | "ship" | "unassigned"
    string AssignmentKind,
    int? AssignmentId,
    string AssignmentName,
    string AssignmentIcon,
    int? AssignmentStarId,
    string AssignmentStarName,
    bool CanHire,
    string HireTooltip,
    bool CanAssign,
    string AssignTooltip,
    bool CanRecall,
    string RecallTooltip,
    bool CanDismiss,
    string DismissTooltip);

public sealed record ColonyLeaderDto(LeaderDto? Leader);

public sealed record LeaderMinimapStarDto(
    int Id,
    string Name,
    float X,
    float Y,
    bool Known,
    bool HasColonies,
    bool HasColonyLeader,
    bool HasShips,
    bool HasShipLeader,
    int? LeaderId);

public sealed record LeaderMinimapLaneDto(float X1, float Y1, float X2, float Y2);

public sealed record LeaderMinimapDto(
    float SizeX,
    float SizeY,
    List<LeaderMinimapStarDto> Stars,
    List<LeaderMinimapLaneDto> Lanes);

public sealed record LeadersOverviewDto(
    int LeadersCount,
    int LeadersMax,
    float PlayerCredits,
    float TotalUpkeep,
    int TravelTurns,
    int RecallTurns,
    string Title,
    string Description,
    string NoLeadersText,
    string DismissWarnTitle,
    string DismissWarnDesc,
    List<LeaderDto> Leaders,
    LeaderMinimapDto Minimap);

public sealed record LeaderColonyTargetDto(
    int ColonyId,
    int PlanetId,
    int StarId,
    string StarName,
    string PlanetName,
    string BiomeIcon,
    string BiomeKey,
    int TravelTurns,
    int NetCredits,
    string MarinesText,
    int MarinesCount,
    int MarinesCapacity,
    int SecurityLevel,
    float SecurityRating,
    int MoralePercent,
    int Strikers,
    int PollutionPercent,
    int FoodNet,
    int Research,
    int Production,
    int Population,
    bool CanAssign,
    bool HasLeader,
    string? AssignedLeaderName,
    bool IsBlockaded,
    string? Reason,
    LeaderGainDto Gain);

public sealed record LeaderShipTargetDto(
    int ShipId,
    string Name,
    string Icon,
    string HullClass,
    string FlagType,
    float HullIntegrity,
    bool HasMovesLeft,
    bool HasLeader,
    string? AssignedLeaderName,
    bool CanAssign);

public sealed record LeaderFleetTargetDto(
    int FleetId,
    string LocationName,
    string LocationIcon,
    int? StarId,
    int TravelTurns,
    int AttackRating,
    int DefenseRating,
    bool IsOrbiting,
    bool IsAtAnomaly,
    bool CanAssignAny,
    List<LeaderShipTargetDto> Ships);

public sealed record LeaderAssignTargetsDto(
    int LeaderId,
    string PostType,
    string PopupTitle,
    string PopupSubtitle,
    List<LeaderColonyTargetDto> Colonies,
    List<int> AssignableStarIds,
    List<LeaderFleetTargetDto> Fleets,
    LeaderMinimapDto Minimap);

/// Popup de líder después del turno (UIStateLeaderPopup). Kind: "new" (líder ofrecido: HIRE / HOLD / DISMISS)
/// o "level" (subió de nivel: elegir bono). El original no muestra popup cuando un líder muere o se va.
public sealed record LeaderPopupDto(
    string Kind,
    string Title,
    LeaderDto Leader);

public sealed partial class GameSession
{
    private partial bool TryDispatchLideres(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "leaders_list":
                result = LdBuildOverview();
                return true;
            case "leader_hire":
                result = LdHire(Program.GetRequiredInt(p, "leaderId"));
                return true;
            case "leader_dismiss":
                result = LdDismiss(Program.GetRequiredInt(p, "leaderId"));
                return true;
            case "leader_hold":
                result = LdHold(Program.GetRequiredInt(p, "leaderId"));
                return true;
            case "leader_assign_targets":
                result = LdBuildAssignTargets(Program.GetRequiredInt(p, "leaderId"));
                return true;
            case "leader_assign":
                result = LdAssign(Program.GetRequiredInt(p, "leaderId"), Program.GetRequiredInt(p, "targetId"));
                return true;
            case "leader_unassign":
                result = LdUnassign(Program.GetRequiredInt(p, "leaderId"));
                return true;
            case "colony_leader":
                result = LdGobernador(Program.GetRequiredInt(p, "colonyId"));
                return true;
            case "leader_upgrade_bonus":
                result = LdUpgradeBonus(Program.GetRequiredInt(p, "leaderId"), Program.GetRequiredInt(p, "bonusIndex"));
                return true;
            default:
                result = null;
                return false;
        }
    }

    // --- Helpers de consulta ---

    private static List<Leader> LdCollectAllLeaders(MajorCivilization civ)
    {
        var seen = new HashSet<int>();
        var list = new List<Leader>();
        if (civ.leaders != null)
        {
            foreach (var l in civ.leaders)
            {
                if (l != null && !l.deleted && l.Valid && seen.Add(l.ID))
                    list.Add(l);
            }
        }
        if (civ.contactedLeaders != null)
        {
            foreach (var l in civ.contactedLeaders)
            {
                if (l != null && !l.deleted && l.Valid && seen.Add(l.ID))
                    list.Add(l);
            }
        }
        return list;
    }

    private Leader LdRequireLeader(MajorCivilization civ, int leaderId)
    {
        var leader = LdCollectAllLeaders(civ).FirstOrDefault(l => l.ID == leaderId);
        if (leader == null)
            throw new ArgumentException($"Leader {leaderId} not found in player's pool.");
        return leader;
    }

    private static string LdFormatBonus(string descTemplate, float value)
    {
        string raw = LocalizeOrRaw(descTemplate);
        if (string.IsNullOrEmpty(raw))
            return value.ToString("0.#", CultureInfo.InvariantCulture);
        try
        {
            return string.Format(CultureInfo.InvariantCulture, raw, value);
        }
        catch
        {
            return raw;
        }
    }

    private static string LdCleanTooltip(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return string.Empty;
        string loc = LocalizeOrRaw(raw);
        // Varias claves BONUS_*_TOOLTIP en leaderbonuses.yaml no existen en la tabla de localización
        if (loc.StartsWith("BONUS_", StringComparison.Ordinal) || loc.StartsWith("TOOLTIP_", StringComparison.Ordinal))
            return string.Empty;
        return loc;
    }

    private static string LdActionLabel(string id, string fallback)
    {
        var info = Leader.GetActionInfo(id);
        string name = string.IsNullOrEmpty(info.nameID) ? string.Empty : LocalizeOrRaw(info.nameID);
        return string.IsNullOrEmpty(name) || name == info.nameID ? fallback : name;
    }

    private static int LdSecurityLevel(float securityRating)
    {
        if (securityRating == 0f) return 0;
        if (securityRating < 0.2f) return 1;
        if (securityRating < 0.4f) return 2;
        if (securityRating < 0.6f) return 3;
        if (securityRating < 0.8f) return 4;
        return 5;
    }

    /// El líder que gobierna el sistema de una colonia propia (GetStarSystemLeader: no cuentan las colonias en revuelta o bloqueadas).
    private ColonyLeaderDto LdGobernador(int colonyId)
    {
        var civ = RequireLocalCiv();
        var col = civ.Colonies.FirstOrDefault(c => c.ID == colonyId) ?? throw new ArgumentException($"Colony {colonyId} not found.");
        var lider = civ.GetStarSystemLeader(col.ColonizedPlanet.homeStar);
        return new ColonyLeaderDto(lider == null ? null : LdToDto(lider, civ));
    }

    // --- Vista principal (SWFLeaders.PopulateInfo) ---

    private LeadersOverviewDto LdBuildOverview()
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        var allLeaders = LdCollectAllLeaders(civ);
        var dtos = allLeaders.Select(l => LdToDto(l, civ)).ToList();

        return new LeadersOverviewDto(
            LeadersCount: allLeaders.Count,
            LeadersMax: u.LeadersMatchMax,
            PlayerCredits: civ.billionCredits,
            TotalUpkeep: civ.CalculateTotalLeadersUpkeep(),
            TravelTurns: Leader.TRAVEL_TURNS,
            RecallTurns: Leader.RECALL_TURNS,
            Title: LocalizeOrRaw("FE_LEADERS"),
            Description: LocalizeOrRaw("FE_LEADERS_DESCRIPTION"),
            NoLeadersText: LocalizeOrRaw("FE_NO_LEADERS"),
            DismissWarnTitle: LocalizeOrRaw("FE_LEADER_DISMISS_WARN_TITLE"),
            DismissWarnDesc: LocalizeOrRaw("FE_LEADER_DISMISS_WARN_DESC"),
            Leaders: dtos,
            Minimap: LdBuildMinimap(u, civ)
        );
    }

    private LeaderDto LdToDto(Leader leader, MajorCivilization civ)
    {
        var currentRank = leader.GetCurrentRankInfo();
        var ranks = leader.Ranks ?? new List<Leader.RankInfo>();
        int level = leader.Level;
        int maxLevel = Math.Max(0, ranks.Count - 1);
        var nextRank = Leader.GetRankInfoByLevel(ranks, Math.Min(level + 1, maxLevel));
        int nextMinXp = string.IsNullOrEmpty(nextRank.id) ? currentRank.minExperience : nextRank.minExperience;

        var bonuses = new List<LeaderBonusDto>();
        foreach (string bonusKey in leader.AllBonuses)
        {
            var lb = SerializedData<LeaderBonus>.Get(bonusKey);
            if (lb == null) continue;
            int idx = leader.GetBonusIndex(bonusKey);
            int curLvl = leader.GetCurrentBonusLevel(bonusKey);
            float val = leader.GetBonusValue(bonusKey);
            bool canUp = leader.CanBonusBeUpgraded(bonusKey);
            float nextVal = canUp ? leader.GetBonusValue(bonusKey, curLvl + 1) : val;
            float nextSal = canUp ? leader.GetSalary(civ, bonusKey) : leader.GetSalary(civ, string.Empty);

            bonuses.Add(new LeaderBonusDto(
                Index: idx,
                Key: bonusKey,
                Name: LocalizeOrRaw(lb.Name).Replace("\n", " "),
                Icon: lb.Icon ?? string.Empty,
                ColorHex: $"#{lb.Color:X6}",
                CurrentLevel: curLvl,
                Value: val,
                FormattedValue: LdFormatBonus(lb.Desc, val),
                Tooltip: LdCleanTooltip(lb.Tooltip),
                IsApplicable: leader.HasApplicableBonus(bonusKey),
                CanUpgrade: canUp,
                NextValue: nextVal,
                NextFormattedValue: LdFormatBonus(lb.Desc, nextVal),
                NextSalary: nextSal
            ));
        }

        float salary = leader.GetSalary(civ, string.Empty);
        float cost = leader.GetCost(civ);

        bool canHire = false, canAssign = false, canRecall = false, canDismiss = false;
        string hireTooltip = LdActionLabel("hire", "Hire");
        string assignTooltip = LdActionLabel("assign", "Assign");
        string recallTooltip = LdActionLabel("recall", "Recall");
        string dismissTooltip = LdActionLabel("dismiss", "Dismiss");

        if (!leader.Hired)
        {
            canHire = civ.billionCredits >= cost;
            if (!canHire) hireTooltip = LocalizeOrRaw("TOOLTIP_LEADER_NOT_ENOUGH_MONEY");
            canDismiss = true;
            canRecall = false;
            canAssign = false;
        }
        else
        {
            bool hasTargets = leader.PostTypeAllowed == Leader.PostType.Colony
                ? civ.Colonies.Any(c => c.CanLeaderBeAssigned(leader))
                : civ.fleets.Any(f => !f.IsDeleted() && f.orbiting != null && !(f.orbiting is Anomaly)
                    && f.Ships.Any(s => !s.IsDeleted() && s.CanLeaderBeAssigned(leader)));

            canAssign = !leader.IsTravelling
                && (!leader.HasPostAssigned || leader.PostAssigned.CanLeaderBeReassigned())
                && hasTargets;
            if (!canAssign)
            {
                if (leader.IsTravelling) assignTooltip = LocalizeOrRaw("TOOLTIP_LEADER_IS_TRAVELLING");
                else if (!hasTargets) assignTooltip = LocalizeOrRaw("TOOLTIP_LEADER_NO_TARGETS");
                else assignTooltip = LocalizeOrRaw("TOOLTIP_LEADER_IS_TRAVELLING");
            }

            canRecall = leader.HasPostAssigned && !leader.IsTravelling;
            if (!canRecall)
            {
                recallTooltip = leader.IsTravelling
                    ? LocalizeOrRaw("TOOLTIP_LEADER_IS_TRAVELLING")
                    : LocalizeOrRaw("TOOLTIP_HAS_NO_ASSIGNMENT");
            }

            canDismiss = !leader.IsTravelling;
            if (!canDismiss) dismissTooltip = LocalizeOrRaw("TOOLTIP_LEADER_IS_TRAVELLING");
        }

        string assignmentKind = "unassigned";
        int? assignmentId = null;
        string assignmentName = string.Empty;
        string assignmentIcon = string.Empty;
        int? assignmentStarId = null;
        string assignmentStarName = string.Empty;

        if (!leader.Hired)
        {
            assignmentKind = "hire";
        }
        else if (leader.HasPostAssigned && leader.PostAssigned is Colony col)
        {
            assignmentKind = "colony";
            assignmentId = col.ID;
            assignmentName = LocalizeOrRaw(col.ColonizedPlanet?.Name ?? string.Empty);
            assignmentIcon = col.ColonizedPlanet?.Biome?.icon ?? string.Empty;
            var star = col.GetNode()?.GetStar();
            if (star != null)
            {
                assignmentStarId = star.ID;
                assignmentStarName = LocalizeOrRaw(star.Name);
            }
        }
        else if (leader.HasPostAssigned && leader.PostAssigned is Ship ship)
        {
            assignmentKind = "ship";
            assignmentId = ship.ID;
            var shipInfo = new ShipInfo(ship);
            assignmentName = LocalizeOrRaw(shipInfo.Blueprint?.GetName() ?? "Ship");
            assignmentIcon = shipInfo.GetIcon() ?? string.Empty;
            var star = ship.GetNode()?.GetStar();
            if (star != null)
            {
                assignmentStarId = star.ID;
                assignmentStarName = LocalizeOrRaw(star.Name);
            }
        }

        string raceName = string.Empty;
        try { raceName = LocalizeOrRaw(leader.Race?.Name ?? string.Empty); } catch { }

        bool contactado = !leader.Hired && civ.contactedLeaders != null && civ.contactedLeaders.Contains(leader);
        return new LeaderDto(
            Id: leader.ID,
            Name: LocalizeOrRaw(leader.Name),
            Title: LocalizeOrRaw(leader.Title),
            Lore: LocalizeOrRaw(leader.Lore),
            PortraitPath: leader.Portrait ?? string.Empty,
            RaceName: raceName,
            Disposition: leader.Disposition.ToString(),
            PostType: leader.PostTypeAllowed == Leader.PostType.Colony ? "colony" : "ship",
            Level: level,
            MaxLevel: maxLevel,
            Experience: leader.Experience,
            CurrentRankMinXp: currentRank.minExperience,
            NextRankMinXp: nextMinXp,
            LevelProgress: level >= maxLevel ? 1f : Math.Clamp(leader.GetCurrentLevelProgress(), 0f, 1f),   // en el último rango el motor divide por un número negativo
            RankName: LocalizeOrRaw(currentRank.Name),
            RankIcon: currentRank.icon ?? string.Empty,
            Hired: leader.Hired,
            // El motor llama OnHold a «tiene dueño y no está contratado», que incluye al recién ofrecido (contactedLeaders);
            // en espera de verdad está solo el que ya pasó por LeaderHold (ProcessUnhandledLeaders), con su cuenta regresiva
            OnHold: leader.OnHold && !contactado,
            IsContacted: contactado,
            TurnsLeftToLeave: leader.OnHold && !contactado ? leader.TurnsLeftToLeave : Leader.MAX_HOLD_TURNS,
            Cost: cost,
            Salary: salary,
            BonusPoints: leader.BonusPoints,
            Bonuses: bonuses,
            HasAssignment: leader.HasPostAssigned,
            IsTravelling: leader.IsTravelling,
            TurnsToArrive: (int)Math.Ceiling(leader.TurnsToArrive),
            AssignmentKind: assignmentKind,
            AssignmentId: assignmentId,
            AssignmentName: assignmentName,
            AssignmentIcon: assignmentIcon,
            AssignmentStarId: assignmentStarId,
            AssignmentStarName: assignmentStarName,
            CanHire: canHire,
            HireTooltip: hireTooltip,
            CanAssign: canAssign,
            AssignTooltip: assignTooltip,
            CanRecall: canRecall,
            RecallTooltip: recallTooltip,
            CanDismiss: canDismiss,
            DismissTooltip: dismissTooltip
        );
    }

    private LeaderMinimapDto LdBuildMinimap(Universe u, MajorCivilization civ)
    {
        var stars = new List<LeaderMinimapStarDto>();
        foreach (var star in u.Stars)
        {
            bool known = civ.IsStarKnown(star);
            bool hasColonies = false, hasColonyLeader = false;
            bool hasShips = false, hasShipLeader = false;
            int? leaderId = null;

            if (known)
            {
                hasColonyLeader = Leader.HasColonyLeadersInSystem(star, civ, out hasColonies);
                hasShipLeader = Leader.HasShipLeadersInSystem(star, civ, out hasShips);
                var sl = civ.GetStarSystemLeader(star) ?? civ.GetFleetLeaderInStarSystem(star);
                if (sl != null) leaderId = sl.ID;
            }

            stars.Add(new LeaderMinimapStarDto(
                Id: star.ID,
                Name: known ? LocalizeOrRaw(star.Name) : "Unknown",
                X: star.Position.x,
                Y: star.Position.y,
                Known: known,
                HasColonies: hasColonies,
                HasColonyLeader: hasColonyLeader,
                HasShips: hasShips,
                HasShipLeader: hasShipLeader,
                LeaderId: leaderId
            ));
        }

        var lanes = new List<LeaderMinimapLaneDto>();
        var added = new HashSet<(int, int)>();
        foreach (var star in civ.ExploredStars)
        {
            foreach (var dest in star.GetNaturalInterstellarConnections())
            {
                if (star.IsBlackHole() && dest.IsBlackHole()) continue;
                int a = Math.Min(star.ID, dest.ID);
                int b = Math.Max(star.ID, dest.ID);
                if (!added.Add((a, b))) continue;
                lanes.Add(new LeaderMinimapLaneDto(
                    star.Root.Position.x, star.Root.Position.y,
                    dest.Root.Position.x, dest.Root.Position.y));
            }
        }

        return new LeaderMinimapDto(u.sizeX, u.sizeY, stars, lanes);
    }

    // --- Destinos de asignación (SWFLeaderColonySelectionPopup / SWFLeaderShipSelectionPopup) ---

    private LeaderAssignTargetsDto LdBuildAssignTargets(int leaderId)
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        var leader = LdRequireLeader(civ, leaderId);
        var minimap = LdBuildMinimap(u, civ);

        if (leader.PostTypeAllowed == Leader.PostType.Colony)
        {
            var colonies = new List<LeaderColonyTargetDto>();
            foreach (var col in civ.Colonies)
            {
                var planet = col.ColonizedPlanet;
                var star = planet.homeStar;
                int netCredits = (int)((col.GetCreditOutput() - col.GetUpkeepValue()) * (1f - (col.IsBlockaded ? Colony.BLOCKADE_INCOME_HIT : 0f)));
                int marines = (int)col.MarinesCount;
                int marinesCap = (int)col.GetMarinesCapacity();
                float secRating = col.GetSecurityRating();
                int moralePct = (int)Math.Round(col.Morale * 100f);
                int polCap = Math.Max(1, planet.Size?.pollutionCapacity ?? 1);
                int polPct = (int)Math.Floor((float)planet.Pollution / polCap * 100f);
                int foodNet = (int)Math.Round(col.GetFoodProduction() - col.GetFoodConsumption());
                int research = (int)Math.Round(col.GetResearchPoints());
                int production = (int)Math.Round(col.GetProductionPoints());
                bool canAssign = col.CanLeaderBeAssigned(leader);
                var assigned = col.GetAssignedLeader();

                string? reason = null;
                if (!canAssign)
                {
                    if (assigned != null) reason = $"Assigned: {LocalizeOrRaw(assigned.Name)}";
                    else if (col.IsBlockaded) reason = "Blockaded";
                    else if (civ.HasAnyStarSystemColonyLeader(star)) reason = "This system has a leader";
                    else reason = "Unavailable";
                }

                colonies.Add(new LeaderColonyTargetDto(
                    ColonyId: col.ID,
                    PlanetId: planet.ID,
                    StarId: star.ID,
                    StarName: LocalizeOrRaw(star.Name),
                    PlanetName: LocalizeOrRaw(planet.Name),
                    BiomeIcon: planet.Biome?.icon ?? string.Empty,
                    BiomeKey: planet.Biome?.key ?? "unknown",
                    TravelTurns: Leader.TRAVEL_TURNS,
                    NetCredits: netCredits,
                    MarinesText: $"{marines}/{marinesCap}",
                    MarinesCount: marines,
                    MarinesCapacity: marinesCap,
                    SecurityLevel: LdSecurityLevel(secRating),
                    SecurityRating: secRating,
                    MoralePercent: moralePct,
                    Strikers: col.Strikers,
                    PollutionPercent: polPct,
                    FoodNet: foodNet,
                    Research: research,
                    Production: production,
                    Population: col.Population,
                    CanAssign: canAssign,
                    HasLeader: assigned != null,
                    AssignedLeaderName: assigned != null ? LocalizeOrRaw(assigned.Name) : null,
                    IsBlockaded: col.IsBlockaded,
                    Reason: reason,
                    Gain: LdGain(col, leader)
                ));
            }

            var assignableStars = colonies.Where(c => c.CanAssign).Select(c => c.StarId).Distinct().ToList();
            return new LeaderAssignTargetsDto(
                LeaderId: leader.ID,
                PostType: "colony",
                PopupTitle: LocalizeOrRaw("FE_LEADER_COLONY_SELECTION_POPUP_TITLE"),
                PopupSubtitle: LocalizeOrRaw("FE_LEADER_COLONY_SELECTION_POPUP_SUBTITLE"),
                Colonies: colonies,
                AssignableStarIds: assignableStars,
                Fleets: new List<LeaderFleetTargetDto>(),
                Minimap: minimap
            );
        }
        else
        {
            var fleets = new List<LeaderFleetTargetDto>();
            foreach (var fleet in civ.fleets.Where(f => f != null && !f.IsDeleted()))
            {
                var activeShips = fleet.Ships.Where(s => s != null && !s.IsDeleted()).ToList();
                if (activeShips.Count == 0) continue;

                var navNode = fleet.orbiting ?? fleet.NextDestination;
                string locName = LdNavNodeName(navNode, civ);
                string locIcon = LdNavNodeIcon(navNode, civ);
                int? starId = navNode?.GetStar()?.ID;

                int attack = 0, defense = 0;
                foreach (var s in activeShips)
                {
                    if (s.blueprint != null)
                    {
                        attack += (int)s.blueprint.GetAttackRating();
                        defense += (int)s.blueprint.GetDefenseRating();
                    }
                }

                bool isOrbiting = fleet.orbiting != null;
                bool isAtAnomaly = fleet.orbiting is Anomaly;

                // Mismo orden que SWFLeaderShipSelectionPopup.FillShips
                var shipInfos = activeShips.Select(s => new ShipInfo(s)).ToList();
                shipInfos.Sort((m1, m2) =>
                {
                    int c = ((uint)m2.Blueprint.hull.hullClass).CompareTo((uint)m1.Blueprint.hull.hullClass);
                    if (c != 0) return c;
                    c = string.Compare(m1.Blueprint.GetName(), m2.Blueprint.GetName(), StringComparison.Ordinal);
                    if (c != 0) return c;
                    c = (m2.Leader != null ? 1 : 0).CompareTo(m1.Leader != null ? 1 : 0);
                    if (c != 0) return c;
                    return m2.HullIntegrity.CompareTo(m1.HullIntegrity);
                });

                var shipDtos = new List<LeaderShipTargetDto>();
                foreach (var si in shipInfos)
                {
                    var ship = si.Reference;
                    var assigned = ship.GetAssignedLeader();
                    bool canAssign = isOrbiting && !isAtAnomaly && ship.CanLeaderBeAssigned(leader);
                    shipDtos.Add(new LeaderShipTargetDto(
                        ShipId: ship.ID,
                        Name: LocalizeOrRaw(si.Blueprint?.GetName() ?? "Ship"),
                        Icon: si.GetIcon() ?? string.Empty,
                        HullClass: LocalizeOrRaw(si.Blueprint?.hull?.GetName() ?? string.Empty),
                        FlagType: si.Blueprint?.hull?.flagType ?? string.Empty,
                        HullIntegrity: Math.Clamp(si.HullIntegrity, 0f, 1f),
                        HasMovesLeft: si.HasMovementsLeft(),
                        HasLeader: assigned != null,
                        AssignedLeaderName: assigned != null ? LocalizeOrRaw(assigned.Name) : null,
                        CanAssign: canAssign
                    ));
                }

                fleets.Add(new LeaderFleetTargetDto(
                    FleetId: fleet.ID,
                    LocationName: locName,
                    LocationIcon: locIcon,
                    StarId: starId,
                    TravelTurns: Leader.TRAVEL_TURNS,
                    AttackRating: attack,
                    DefenseRating: defense,
                    IsOrbiting: isOrbiting,
                    IsAtAnomaly: isAtAnomaly,
                    CanAssignAny: isOrbiting && !isAtAnomaly && shipDtos.Any(s => s.CanAssign),
                    Ships: shipDtos
                ));
            }

            var assignableStars = fleets.Where(f => f.CanAssignAny && f.StarId.HasValue).Select(f => f.StarId!.Value).Distinct().ToList();
            return new LeaderAssignTargetsDto(
                LeaderId: leader.ID,
                PostType: "ship",
                PopupTitle: LocalizeOrRaw("FE_LEADER_SHIP_SELECTION_POPUP_TITLE"),
                PopupSubtitle: LocalizeOrRaw("FE_LEADER_SHIP_SELECTION_POPUP_SUBTITLE"),
                Colonies: new List<LeaderColonyTargetDto>(),
                AssignableStarIds: assignableStars,
                Fleets: fleets,
                Minimap: minimap
            );
        }
    }

    private static string LdNavNodeName(NavigationNode? navNode, MajorCivilization civ)
    {
        if (navNode == null) return "Deep Space";
        if (navNode is Warpgate wg) return LocalizeOrRaw(wg.homeStar.Name);   // sin «X to Y»: «Fleet at X to Y» no se entiende
        if (navNode is Anomaly)
            return LocalizeOrRaw("FE_ANOMALY");
        if (navNode is Star)
            return LocalizeOrRaw(navNode.Name);
        if (navNode is Planet p)
            return p.WasExploredBy(civ) ? LocalizeOrRaw(p.Name) : LocalizeOrRaw("PLANET_UNEXPLORED");
        return LocalizeOrRaw(navNode.Name);
    }

    private static string LdNavNodeIcon(NavigationNode? navNode, MajorCivilization civ)
    {
        if (navNode is Anomaly) return "assets/empire_management/anomaly.png";
        if (navNode is Warpgate) return "assets/empire_management/warpgate.png";
        if (navNode is Star) return "assets/empire_management/blackhole.png";
        if (navNode is Planet p)
            return p.WasExploredBy(civ) ? (p.Biome?.icon ?? "assets/empire_management/unknown.png") : "assets/empire_management/unknown.png";
        return string.Empty;
    }

    // --- Acciones reales del motor ---

    private LeadersOverviewDto LdHire(int leaderId)
    {
        var civ = RequireLocalCiv();
        var leader = LdRequireLeader(civ, leaderId);
        if (leader.Hired)
            throw new InvalidOperationException("Leader is already hired.");
        float cost = leader.GetCost(civ);
        if (civ.billionCredits < cost)
            throw new InvalidOperationException($"Not enough credits to hire {LocalizeOrRaw(leader.Name)} (need {cost:0} BC).");

        FlRun(new ActionLeaderBase(civ, leader, ActionType.LeaderHire));
        return LdBuildOverview();
    }

    private LeadersOverviewDto LdDismiss(int leaderId)
    {
        var civ = RequireLocalCiv();
        var leader = LdRequireLeader(civ, leaderId);
        if (leader.Hired && leader.IsTravelling)
            throw new InvalidOperationException("Cannot dismiss a leader while travelling.");

        FlRun(new ActionLeaderBase(civ, leader, ActionType.LeaderDismiss));
        return LdBuildOverview();
    }

    private LeadersOverviewDto LdHold(int leaderId)
    {
        var civ = RequireLocalCiv();
        var leader = LdRequireLeader(civ, leaderId);
        if (leader.Hired)
            throw new InvalidOperationException("Leader is already hired.");

        FlRun(new ActionLeaderBase(civ, leader, ActionType.LeaderHold));
        return LdBuildOverview();
    }

    private LeadersOverviewDto LdAssign(int leaderId, int targetId)
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        var leader = LdRequireLeader(civ, leaderId);
        if (!leader.Hired)
            throw new InvalidOperationException("Leader must be hired before assigning.");
        if (leader.IsTravelling)
            throw new InvalidOperationException("Cannot reassign a leader while travelling.");
        if (leader.HasPostAssigned && !leader.PostAssigned.CanLeaderBeReassigned())
            throw new InvalidOperationException("Leader cannot be reassigned from the current post.");

        // Solo colonias y naves activas propias, como las listas de LdAssignTargets (#6)
        ObjectBase? obj = civ.Colonies.FirstOrDefault(c => c.ID == targetId && !c.IsDeleted())
            ?? (ObjectBase?)civ.fleets.Where(f => f != null && !f.IsDeleted())
                .SelectMany(f => f.Ships).FirstOrDefault(s => s != null && s.ID == targetId && !s.IsDeleted())
            ?? throw new ArgumentException($"Assignment target {targetId} is not one of your colonies or ships.");
        if (obj is not Leader.IAssignment post)
            throw new ArgumentException($"Object {targetId} is not a valid leader assignment.");
        if (post.GetPostType() != leader.PostTypeAllowed)
            throw new InvalidOperationException($"Leader post type mismatch ({leader.PostTypeAllowed} vs {post.GetPostType()}).");
        if (post is Ship ship && ship.GetFleet()?.orbiting is Anomaly)
            throw new InvalidOperationException("Cannot assign a leader to a ship at an anomaly.");
        if (!post.CanLeaderBeAssigned(leader))
            throw new InvalidOperationException("Leader cannot be assigned to that target.");

        FlRun(new ActionLeaderAssign(civ, leader, post));
        return LdBuildOverview();
    }

    private LeadersOverviewDto LdUnassign(int leaderId)
    {
        var civ = RequireLocalCiv();
        var leader = LdRequireLeader(civ, leaderId);
        if (!leader.Hired || !leader.HasPostAssigned)
            throw new InvalidOperationException("Leader has no assignment to recall from.");
        if (leader.IsTravelling)
            throw new InvalidOperationException("Leader is already travelling.");

        FlRun(new ActionLeaderAssign(civ, leader, null));
        return LdBuildOverview();
    }

    private LeadersOverviewDto LdUpgradeBonus(int leaderId, int bonusIndex)
    {
        var civ = RequireLocalCiv();
        var leader = LdRequireLeader(civ, leaderId);
        if (!leader.Hired)
            throw new InvalidOperationException("Leader must be hired.");
        if (leader.BonusPoints <= 0)
            throw new InvalidOperationException("Leader has no available bonus points.");
        if (leader.AllBonuses.FirstOrDefault(b => leader.GetBonusIndex(b) == bonusIndex) is not { } bonus || !leader.CanBonusBeUpgraded(bonus))
            throw new InvalidOperationException("That skill can't be improved.");

        FlRun(new ActionLeaderBonusLevelUp(leader, bonusIndex));
        return LdBuildOverview();
    }

    /// Popups que corresponden al terminar el turno, igual que StageGalaxyView al llegar TurnComplete:
    /// CheckForLeveledLeaders (contratados con puntos de bono) y luego CheckForContactedLeaders (ofrecidos sin decidir).
    /// El estado se deriva de la civilización, así que un líder que el jugador no atiende vuelve a salir el turno siguiente
    /// si es de nivel; los ofrecidos los resuelve el motor como «en espera» al próximo turno (ProcessUnhandledLeaders).
    private List<LeaderPopupDto>? LdPopupsDelTurno()
    {
        var civ = RequireLocalCiv();
        var list = new List<LeaderPopupDto>();
        foreach (var l in (civ.leaders ?? new()).ToList())
        {
            // Sin bonos mejorables no hay nada que elegir: no se muestra (el original dejaría el popup sin opciones)
            if (l == null || l.deleted || !l.Valid || !l.Hired || l.BonusPoints <= 0) continue;
            if (!l.AllBonuses.Any(b => l.CanBonusBeUpgraded(b))) continue;
            list.Add(new LeaderPopupDto("level", LocalizeOrRaw("FE_LEVEL_LEADER"), LdToDto(l, civ)));
        }
        foreach (var l in (civ.contactedLeaders ?? new()).ToList())
        {
            if (l == null || l.deleted || !l.Valid || l.Hired) continue;
            list.Add(new LeaderPopupDto("new", LocalizeOrRaw("FE_NEW_LEADER"), LdToDto(l, civ)));
        }
        return list.Count == 0 ? null : list;
    }
}
