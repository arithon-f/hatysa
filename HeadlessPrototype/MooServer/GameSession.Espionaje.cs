using System.Globalization;
using System.Reflection;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Espionage;
using Backend.Galaxy;
using Backend.Notifications;
using Backend.Settlements;

namespace MooServer;

// Pantalla de Espionaje: entrenamiento/cancelación de agentes, asignación de misiones de imperio y colonia,
// contraespionaje/retiro, ocultar/dormir, despido, gestión de espías enemigos capturados y reportes recientes.
// Todas las mutaciones ejecutan las acciones reales del motor vía Server.RunAndBroadcast.

public sealed record EspionageTrainingDto(
    bool CanTrain,
    bool IsTraining,
    bool CanAfford,
    string ButtonKey,
    string ButtonText,
    int Cost,
    int Eta,
    double Progress,
    double NextProgress,
    int StartingLevel,
    string TraineeName,
    string TraineePortraitPath,
    double MaintenanceCost
);

public sealed record EspionageAgentDto(
    int Id,
    string Name,
    string PortraitPath,
    int Level,
    double LevelProgress,
    double MaintenanceCost,
    double OffensiveRating,
    string State,
    string StateLabel,
    string StateDescription,
    string StateIconPath,
    bool IsCaptive,
    bool InTransit,
    bool IsSleeping,
    bool IsInfiltrated,
    bool CanReceiveOrders,
    int Eta,
    double Progress,
    double NextProgress,
    int RetreatEta,
    int LocationId,
    string LocationName,
    int? LocationOwnerCivId,
    bool IsAtHome,
    string LocalAuthorityLogoPath,
    string LocalAuthorityColorHex,
    int InfiltratedEmpireId,
    int InfiltratedColonyPlanetId,
    int? TargetEmpireId,
    int? TargetColonyPlanetId,
    string? CurrentMissionKey,
    string? CurrentMissionName,
    string? CurrentMissionDescription,
    string? CurrentMissionIconPath,
    int CurrentMissionRiskLevel,
    bool CurrentMissionIsSelf,
    bool CurrentMissionProvidesInfiltration,
    bool CanHold,
    bool CanRecall,
    bool CanCounterEspionage,
    bool CanDismiss,
    bool CanNegotiate,
    int MissionTurns,
    int MissionTurnsDone
);

public sealed record EspionageMissionDto(
    string Key,
    string Name,
    string Description,
    string IconPath,
    string ThumbnailPath,
    string LocationType,
    int Length,
    int RiskLevel,
    double RiskFactor,
    bool ProvidesInfiltration,
    bool IsBasicIntelligence,
    bool IsInfiltrateColony,
    double ExperienceReward,
    bool Enabled,
    bool IsCurrentMission,
    bool CanStartNow,
    bool NeedsTargetChoice
);

public sealed record EspionageTargetColonyDto(
    int PlanetId,
    int ColonyId,
    string Name,
    string StarName,
    string BiomeKey,
    string BiomeIconPath,
    int Population,
    double SecurityRating,
    int SecurityLevel,
    bool InRevolt
);

public sealed record EspionageTargetEmpireDto(
    int CivId,
    string Name,
    string RaceAssetFolder,
    string ColorHex,
    string LogoPath,
    double SecurityRating,
    int SecurityLevel,
    bool HasNoSpiesAgreement,
    List<EspionageTargetColonyDto> Colonies
);

public sealed record EspionageCapturedSpyDto(
    int AgentId,
    int MissionId,
    string Name,
    string PortraitPath,
    int OwnerCivId,
    string OwnerName,
    string OwnerRaceAssetFolder,
    string OwnerColorHex,
    string OwnerLogoPath,
    string LocationName,
    int Level,
    double LevelProgress,
    bool CanNegotiate,
    bool CanRelease,
    bool CanKill
);

public sealed record EspionageReportDto(
    int Id,
    string Title,
    string Description,
    string Icon,
    string Kind
);

public sealed record EspionageOverviewDto(
    int Turn,
    int LocalCivId,
    string LocalName,
    string LocalRaceAssetFolder,
    string LocalColorHex,
    string LocalLogoPath,
    int SecurityLevel,
    double EmpireSecurityRating,
    double OffensiveRating,
    bool HasSpyCenter,
    string? SpyCenterColonyName,
    string? UnavailableMessage,
    int AgentCount,
    int MaxAgentCount,
    double Credits,
    int? SelectedAgentId,
    int? SelectedEmpireId,
    int? SelectedPlanetId,
    EspionageTrainingDto Training,
    List<EspionageAgentDto> Agents,
    List<EspionageMissionDto> EmpireMissions,
    List<EspionageMissionDto> ColonyMissions,
    List<EspionageTargetEmpireDto> EligibleEmpires,
    List<EspionageCapturedSpyDto> CapturedSpies,
    List<EspionageReportDto> Reports
);

public sealed partial class GameSession
{
    private partial bool TryDispatchEspionaje(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "espionage_overview":
                result = GetEspionageOverview(
                    Program.GetNullableInt(p, "agentId"),
                    Program.GetNullableInt(p, "targetEmpireId"),
                    Program.GetNullableInt(p, "targetPlanetId"));
                return true;
            case "espionage_train":
                result = EspTrainSpy();
                return true;
            case "espionage_cancel_train":
                result = EspCancelTrainSpy();
                return true;
            case "espionage_assign_mission":
                result = EspAssignMission(
                    Program.GetRequiredInt(p, "agentId"),
                    Program.GetRequiredInt(p, "targetId"),
                    Program.GetString(p, "missionKey") ?? throw new ArgumentException("Missing missionKey."));
                return true;
            case "espionage_hold":
                result = EspHoldAgent(Program.GetRequiredInt(p, "agentId"));
                return true;
            case "espionage_recall":
                result = EspRecallAgent(Program.GetRequiredInt(p, "agentId"));
                return true;
            case "espionage_counter":
                result = EspCounterEspionage(Program.GetRequiredInt(p, "agentId"));
                return true;
            case "espionage_dismiss":
                result = EspDismissAgent(Program.GetRequiredInt(p, "agentId"));
                return true;
            case "espionage_release_prisoner":
                result = EspReleasePrisoner(Program.GetRequiredInt(p, "missionId"));
                return true;
            case "espionage_kill_prisoner":
                result = EspKillPrisoner(Program.GetRequiredInt(p, "missionId"));
                return true;
            default:
                result = null;
                return false;
        }
    }

    public EspionageOverviewDto GetEspionageOverview(int? focusAgentId = null, int? targetEmpireId = null, int? targetPlanetId = null)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        var agents = localCiv.GetSpyAgents().ToList();
        var spyCenter = localCiv.GetSpyCenterLocation();

        string? unavailable = null;
        if (u.LiveMajorCivs.Count() <= 1)
            unavailable = EspLoc("FE_NO_ENEMY_RACES", "There are no enemy empires left in the galaxy.");
        else if (spyCenter == null && agents.Count == 0)
            unavailable = EspLoc("FE_NO_SPY_CENTER", "Build a Spy Center in one of your colonies to train espionage agents.");

        // Entrenamiento (SWFEspionage.FillTrainData)
        bool canTrainFlag = localCiv.CanTrainAgents();
        bool isTraining = localCiv.IsTrainingAgent();
        bool canAfford = localCiv.CanAffordAgent();
        bool canTrainNow = canTrainFlag && !isTraining && canAfford;
        string trainBtnKey;
        if (canTrainFlag)
        {
            if (isTraining) trainBtnKey = "TRAIN_BUTTON_IN_PROGRESS";
            else if (!canAfford) trainBtnKey = "TRAIN_BUTTON_NO_CASH";
            else trainBtnKey = "TRAIN_BUTTON_TRAIN_AGENT";
        }
        else if (spyCenter == null)
            trainBtnKey = "TRAIN_BUTTON_NO_SPY_CENTER";
        else if (localCiv.GetAgentCount() >= localCiv.GetMaxAgentCount())
            trainBtnKey = "TRAIN_BUTTON_MAX_AGENTS";
        else
            trainBtnKey = "TRAIN_BUTTON_NO_SPY_CENTER";

        int nextIdx = isTraining ? localCiv.agentIndex : localCiv.agentIndex;
        string traineeNameKey = SpyAgent.AGENT_NAMES[nextIdx % SpyAgent.AGENT_NAMES.Length];
        string traineePortrait = EspPortraitPath(localCiv.race, (nextIdx % 15 + 1) + ".png");
        int startLvl = localCiv.GetStartingSpyLevel();
        double traineeMaint = SpyAgent.BASE_MAINTENANCE_COST + (startLvl - 1) * SpyAgent.MAINTENANCE_FACTOR;

        var training = new EspionageTrainingDto(
            CanTrain: canTrainNow,
            IsTraining: isTraining,
            CanAfford: canAfford,
            ButtonKey: trainBtnKey,
            ButtonText: EspTrainButtonFallback(trainBtnKey),
            Cost: localCiv.GetAgentTrainingCost(),
            Eta: localCiv.GetETAToNextAgent(),
            Progress: isTraining ? Math.Clamp(localCiv.GetAgentTrainingProgress(), 0f, 1f) : 0.0,
            NextProgress: isTraining ? Math.Clamp(localCiv.GetNextTurnTrainingProgress(), 0f, 1f) : 0.0,
            StartingLevel: startLvl,
            TraineeName: LocalizeOrRaw(traineeNameKey),
            TraineePortraitPath: traineePortrait,
            MaintenanceCost: traineeMaint
        );

        // Imperios y colonias elegibles
        var eligibleEmpiresRaw = localCiv.GetEspionageEligibleEmpires().Where(e => e != null && e.IsAlive).ToList();
        var eligibleEmpires = new List<EspionageTargetEmpireDto>(eligibleEmpiresRaw.Count);
        foreach (var emp in eligibleEmpiresRaw)
        {
            var colsRaw = localCiv.GetEspionageEligibleColonies(emp)?.ToList() ?? new List<KnownColonyData>();
            var cols = new List<EspionageTargetColonyDto>(colsRaw.Count);
            foreach (var kc in colsRaw)
            {
                if (kc?.ColonizedPlanet == null) continue;
                int planetId = kc.ColonizedPlanet.ID;
                string starName = kc.ColonizedPlanet.PlanetBase?.homeStar != null
                    ? LocalizeOrRaw(kc.ColonizedPlanet.PlanetBase.homeStar.Name)
                    : string.Empty;
                cols.Add(new EspionageTargetColonyDto(
                    PlanetId: planetId,
                    ColonyId: kc.ID,
                    Name: LocalizeOrRaw(kc.ColonizedPlanet.Name),
                    StarName: starName,
                    BiomeKey: kc.ColonizedPlanet.Biome?.key ?? string.Empty,
                    BiomeIconPath: kc.ColonizedPlanet.Biome?.icon ?? string.Empty,
                    Population: kc.CurrentPopulation,
                    SecurityRating: kc.SecurityRating,
                    SecurityLevel: TopBarSecurityLevel(kc.SecurityRating),
                    InRevolt: kc.IsInRevolt
                ));
            }
            string folder = ResolveRaceAssetFolder(emp.race);
            eligibleEmpires.Add(new EspionageTargetEmpireDto(
                CivId: emp.ID,
                Name: LocalizeOrRaw(emp.Name),
                RaceAssetFolder: folder,
                ColorHex: RaceColorHex(emp.race),
                LogoPath: emp.race?.logo ?? $"assets/races/{folder}/logo.png",
                SecurityRating: emp.GetEmpireSecurity(),
                SecurityLevel: TopBarSecurityLevel(emp.GetEmpireSecurity()),
                HasNoSpiesAgreement: localCiv.diplomacy.HasNoSpiesAgreement(emp),
                Colonies: cols
            ));
        }

        // Lista de agentes propios
        var agentDtos = new List<EspionageAgentDto>(agents.Count);
        foreach (var ag in agents)
            agentDtos.Add(BuildAgentDto(localCiv, ag));

        // Resolver selección actual para calcular riesgos y habilitación de misiones (SWFEspionage.FillMissionList)
        SpyAgent? selectedAgent = focusAgentId.HasValue
            ? agents.FirstOrDefault(a => a.ID == focusAgentId.Value)
            : agents.FirstOrDefault();

        MajorCivilization? selectedEmpire = null;
        KnownColonyData? selectedColony = null;

        if (targetEmpireId.HasValue)
            selectedEmpire = eligibleEmpiresRaw.FirstOrDefault(e => e.ID == targetEmpireId.Value);
        if (selectedEmpire == null && selectedAgent != null)
        {
            var agentTargetEmp = selectedAgent.GetTargetEmpire();
            if (agentTargetEmp != null && agentTargetEmp.ID != localCiv.ID && agentTargetEmp.IsAlive)
                selectedEmpire = agentTargetEmp;
            else if (selectedAgent.GetTargetColony()?.Owner is MajorCivilization colOwner && colOwner.ID != localCiv.ID && colOwner.IsAlive)
                selectedEmpire = colOwner;
        }
        if (selectedEmpire == null)
            selectedEmpire = eligibleEmpiresRaw.FirstOrDefault();

        if (targetPlanetId.HasValue && selectedEmpire != null)
        {
            selectedColony = localCiv.GetEspionageEligibleColonies(selectedEmpire)?
                .FirstOrDefault(c => c.ColonizedPlanet != null && c.ColonizedPlanet.ID == targetPlanetId.Value);
        }
        if (selectedColony == null && selectedAgent != null)
        {
            var agCol = selectedAgent.GetTargetColony();
            if (agCol != null && (selectedEmpire == null || agCol.Owner == selectedEmpire))
                selectedColony = agCol;
        }
        if (selectedColony == null && selectedEmpire != null)
            selectedColony = localCiv.GetEspionageEligibleColonies(selectedEmpire)?.FirstOrDefault();

        // Catálogo de misiones (imperio y colonia) con riesgo real del motor
        // SpyAgent.OnTurn: perk, entrenamiento telepático y bono de líder, truncado a entero
        float expMod = (float)typeof(MajorCivilization).GetMethod("GetSpyExperienceModifier", BindingFlags.Instance | BindingFlags.NonPublic)!.Invoke(localCiv, null)!;

        var allMissionTypes = SerializedData<MissionType>.ToArray();
        var empireMissions = allMissionTypes
            .Where(m => m.Effects != null && !m.Effects.Contains(MissionEffect.Hide)
                && m.Target == MissionTarget.Others
                && m.LocationType == MissionLocationType.Empire)
            .OrderBy(m => m.displayOrder)
            .Select(m => BuildMissionDto(localCiv, selectedAgent, selectedEmpire, selectedColony, m, eligibleEmpiresRaw.Count > 0, expMod))
            .ToList();

        var colonyMissions = allMissionTypes
            .Where(m => m.Effects != null && !m.Effects.Contains(MissionEffect.Hide)
                && m.Target == MissionTarget.Others
                && m.LocationType == MissionLocationType.Colony)
            .OrderBy(m => m.displayOrder)
            .Select(m => BuildMissionDto(localCiv, selectedAgent, selectedEmpire, selectedColony, m, eligibleEmpiresRaw.Count > 0, expMod))
            .ToList();

        // Espías enemigos capturados (SWFCapturedSpiesPopup)
        var capturedRaw = localCiv.GetCapturedAgents() ?? Array.Empty<SpyAgent>();
        var capturedDtos = new List<EspionageCapturedSpyDto>(capturedRaw.Length);
        foreach (var cap in capturedRaw)
        {
            if (cap == null || cap.Alegiance == null) continue;
            string ownerFolder = ResolveRaceAssetFolder(cap.Alegiance.race);
            bool canNeg = !EspRepulsesTreaties(cap.Alegiance) && !EspRepulsesTreaties(localCiv);
            int missionId = cap.CurrentAssignment?.ID ?? -1;
            capturedDtos.Add(new EspionageCapturedSpyDto(
                AgentId: cap.ID,
                MissionId: missionId,
                Name: LocalizeOrRaw(cap.Name),
                PortraitPath: EspPortraitPath(cap.Alegiance.race, cap.PortraitKey),
                OwnerCivId: cap.Alegiance.ID,
                OwnerName: LocalizeOrRaw(cap.Alegiance.Name),
                OwnerRaceAssetFolder: ownerFolder,
                OwnerColorHex: RaceColorHex(cap.Alegiance.race),
                OwnerLogoPath: cap.Alegiance.race?.logo ?? $"assets/races/{ownerFolder}/logo.png",
                LocationName: EspAgentLocationName(cap),
                Level: cap.AgentLevel,
                LevelProgress: double.IsNaN(cap.LvlProgress) || double.IsInfinity(cap.LvlProgress) ? 0.0 : Math.Clamp(cap.LvlProgress, 0f, 1f),
                CanNegotiate: canNeg,
                CanRelease: missionId > 0,
                CanKill: missionId > 0
            ));
        }

        // Reportes recientes de espionaje en las notificaciones del jugador
        var reports = BuildEspionageReports(localCiv);

        string localFolder = ResolveRaceAssetFolder(localCiv.race);
        return new EspionageOverviewDto(
            Turn: u.turn,
            LocalCivId: localCiv.ID,
            LocalName: LocalizeOrRaw(localCiv.Name),
            LocalRaceAssetFolder: localFolder,
            LocalColorHex: RaceColorHex(localCiv.race),
            LocalLogoPath: localCiv.race?.logo ?? $"assets/races/{localFolder}/logo.png",
            SecurityLevel: TopBarSecurityLevel(localCiv.GetEmpireSecurity()),
            EmpireSecurityRating: localCiv.GetEmpireSecurity(),
            OffensiveRating: localCiv.GetOffensiveRating(),
            HasSpyCenter: spyCenter != null,
            SpyCenterColonyName: spyCenter != null ? LocalizeOrRaw(spyCenter.ColonizedPlanet?.Name) : null,
            UnavailableMessage: unavailable,
            AgentCount: localCiv.GetAgentCount(),
            MaxAgentCount: localCiv.GetMaxAgentCount(),
            Credits: localCiv.billionCredits,
            SelectedAgentId: selectedAgent?.ID,
            SelectedEmpireId: selectedEmpire?.ID,
            SelectedPlanetId: selectedColony?.ColonizedPlanet?.ID,
            Training: training,
            Agents: agentDtos,
            EmpireMissions: empireMissions,
            ColonyMissions: colonyMissions,
            EligibleEmpires: eligibleEmpires,
            CapturedSpies: capturedDtos,
            Reports: reports
        );
    }

    // MARK: - Acciones del motor

    private EspionageOverviewDto EspTrainSpy()
    {
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        if (!localCiv.CanTrainAgents())
            throw new InvalidOperationException("Cannot train agents (missing Spy Center or at maximum capacity).");
        if (localCiv.IsTrainingAgent())
            throw new InvalidOperationException("An agent is already in training.");
        if (!localCiv.CanAffordAgent())
            throw new InvalidOperationException($"Not enough credits ({localCiv.GetAgentTrainingCost()} BC required).");

        var action = new ActionTrainSpy(localCiv.ID);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return GetEspionageOverview();
    }

    private EspionageOverviewDto EspCancelTrainSpy()
    {
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        if (!localCiv.IsTrainingAgent())
            throw new InvalidOperationException("No agent is currently in training.");

        var action = new ActionCancelSpyTraining(localCiv.ID);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        return GetEspionageOverview();
    }

    private EspionageOverviewDto EspAssignMission(int agentId, int targetId, string missionKey)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var agent = RequireOwnedAgent(localCiv, agentId);
        if (!agent.CanReceiveOrders())
            throw new InvalidOperationException("Agent cannot receive orders right now (in transit or captive).");
        if (!SerializedData<MissionType>.Has(missionKey))
            throw new ArgumentException($"Unknown missionKey: {missionKey}");

        var mission = SerializedData<MissionType>.Get(missionKey);
        var targetObj = u.GetObject(targetId) ?? throw new ArgumentException($"Target {targetId} not found.");
        if (mission.LocationType == MissionLocationType.Empire)
        {
            if (targetObj is not MajorCivilization targetEmp || !mission.ValidTarget(localCiv, targetEmp))
                throw new InvalidOperationException("Invalid target empire for this mission.");
        }
        else if (mission.LocationType == MissionLocationType.Colony)
        {
            if (targetObj is not CelestialBody cb)
                throw new InvalidOperationException("Invalid target colony planet for this mission.");
            var kc = localCiv.GetKnownColony(cb);
            if (kc == null || kc.Owner is not MajorCivilization owner || !mission.ValidTarget(localCiv, owner))
                throw new InvalidOperationException("Target colony is not eligible for this mission.");
        }

        // Mismas condiciones que la consulta: solo misiones listadas, contra blancos elegibles, y canStartNow
        if (mission.Effects == null || mission.Effects.Contains(MissionEffect.Hide) || mission.Target != MissionTarget.Others)
            throw new InvalidOperationException("That mission can't be assigned.");
        var elegibles = localCiv.GetEspionageEligibleEmpires().Where(e => e != null && e.IsAlive).ToList();
        MajorCivilization? empObjetivo = targetObj as MajorCivilization;
        KnownColonyData? colObjetivo = null;
        if (targetObj is CelestialBody cuerpo && localCiv.GetKnownColony(cuerpo)?.Owner is MajorCivilization dueno)
        {
            empObjetivo = dueno;
            colObjetivo = localCiv.GetEspionageEligibleColonies(dueno)?.FirstOrDefault(c => c.ColonizedPlanet?.ID == targetId)
                ?? throw new InvalidOperationException("Target colony is not eligible for this mission.");
        }
        if (empObjetivo == null || !elegibles.Any(e => e.ID == empObjetivo.ID))
            throw new InvalidOperationException("Invalid target empire for this mission.");
        if (!EspPuedeIniciar(localCiv, agent, empObjetivo, colObjetivo, mission, elegibles.Count > 0).CanStartNow)
            throw new InvalidOperationException("This agent can't start that mission right now.");

        var action = new ActionAssignMission(agent, new AvailableAssignment(targetId, mission));
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        localCiv.RefreshNotificationValidity();

        int? empId = targetObj is MajorCivilization mc ? mc.ID : (targetObj is CelestialBody body ? (localCiv.GetKnownColony(body)?.Owner as MajorCivilization)?.ID : null);
        int? plId = targetObj is CelestialBody pl ? pl.ID : null;
        return GetEspionageOverview(agent.ID, empId, plId);
    }

    private EspionageOverviewDto EspHoldAgent(int agentId)
    {
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var agent = RequireOwnedAgent(localCiv, agentId);
        if (!agent.CanReceiveOrders())
            throw new InvalidOperationException("Agent cannot receive orders right now.");

        bool isAtHome = agent.GetLocalAuthority() == agent.Alegiance.race;
        if (isAtHome)
        {
            var action = new ActionSleepAgent(agent.ID);
            action.senderPlayerID = _localPlayerId;
            server.RunAndBroadcast(action);
        }
        else
        {
            string key = agent.GetLocation() is MajorCivilization ? "hide_empire" : "hide";
            var mission = SerializedData<MissionType>.Get(key);
            var action = new ActionAssignMission(agent, new AvailableAssignment(agent.GetLocationID(), mission));
            action.senderPlayerID = _localPlayerId;
            server.RunAndBroadcast(action);
        }
        DrainNetworkPackets();
        localCiv.RefreshNotificationValidity();
        return GetEspionageOverview(agent.ID);
    }

    private EspionageOverviewDto EspRecallAgent(int agentId)
    {
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var agent = RequireOwnedAgent(localCiv, agentId);
        if (!agent.CanReceiveOrders())
            throw new InvalidOperationException("Agent cannot be recalled right now.");
        if (agent.GetLocalAuthority() == agent.Alegiance.race)
            throw new InvalidOperationException("Agent is already in your empire.");

        var action = new ActionRecallSpy(agent.ID);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        localCiv.RefreshNotificationValidity();
        return GetEspionageOverview(agent.ID);
    }

    private EspionageOverviewDto EspCounterEspionage(int agentId)
    {
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var agent = RequireOwnedAgent(localCiv, agentId);
        if (!agent.CanReceiveOrders())
            throw new InvalidOperationException("Agent cannot receive orders right now.");

        if (agent.GetLocalAuthority() != agent.Alegiance.race)
        {
            // En el extranjero: retirar al hogar activa counter_espionage automáticamente al llegar
            var recall = new ActionRecallSpy(agent.ID);
            recall.senderPlayerID = _localPlayerId;
            server.RunAndBroadcast(recall);
        }
        else
        {
            var mission = SerializedData<MissionType>.Get("counter_espionage");
            var assign = new ActionAssignMission(agent, new AvailableAssignment(localCiv.ID, mission));
            assign.senderPlayerID = _localPlayerId;
            server.RunAndBroadcast(assign);
        }
        DrainNetworkPackets();
        localCiv.RefreshNotificationValidity();
        return GetEspionageOverview(agent.ID);
    }

    private EspionageOverviewDto EspDismissAgent(int agentId)
    {
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var agent = RequireOwnedAgent(localCiv, agentId);
        if (agent.InTransit)
            throw new InvalidOperationException("Cannot dismiss an agent while in transit.");

        var action = new ActionDismissSpy(localCiv.ID, agent.ID);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        localCiv.RefreshNotificationValidity();
        return GetEspionageOverview();
    }

    private EspionageOverviewDto EspReleasePrisoner(int missionId)
    {
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var captured = localCiv.GetCapturedAgents()
            .FirstOrDefault(a => a?.CurrentAssignment != null && a.CurrentAssignment.ID == missionId)
            ?? throw new ArgumentException($"Captured spy mission {missionId} not found.");

        var action = new ActionReleaseSpies(captured.CurrentAssignment.ID);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        localCiv.RefreshNotificationValidity();
        return GetEspionageOverview();
    }

    private EspionageOverviewDto EspKillPrisoner(int missionId)
    {
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var captured = localCiv.GetCapturedAgents()
            .FirstOrDefault(a => a?.CurrentAssignment != null && a.CurrentAssignment.ID == missionId)
            ?? throw new ArgumentException($"Captured spy mission {missionId} not found.");

        var action = new ActionKillSpies(captured.CurrentAssignment.ID);
        action.senderPlayerID = _localPlayerId;
        server.RunAndBroadcast(action);
        DrainNetworkPackets();
        localCiv.RefreshNotificationValidity();
        return GetEspionageOverview();
    }

    // MARK: - Helpers de mapeo (replicando SWFEspionage.cs y UIStateEspionage.cs)

    private static SpyAgent RequireOwnedAgent(MajorCivilization localCiv, int agentId)
    {
        return localCiv.GetSpyAgents().FirstOrDefault(a => a.ID == agentId)
            ?? throw new ArgumentException($"Spy agent {agentId} not found in your agency.");
    }

    private static EspionageAgentDto BuildAgentDto(MajorCivilization localCiv, SpyAgent agent)
    {
        var state = agent.GetAgentState();
        var mission = agent.GetCurrentMission();
        var localAuth = agent.GetLocalAuthority() ?? localCiv.race;
        bool isAtHome = localAuth == agent.Alegiance.race;
        bool isSelfMission = mission != null && mission.Target == MissionTarget.Self;

        string stateKey = state switch
        {
            SpyState.Training => "training",
            SpyState.Unassigned => "unassigned",
            SpyState.Sleeping => "sleeping",
            SpyState.InTransit => "in_transit",
            SpyState.Captured => "captured",
            SpyState.Active => "active",
            _ => "unassigned"
        };

        string stateLabel = (mission != null && !agent.IsCaptive && !agent.InTransit)
            ? LocalizeOrRaw(mission.Name)
            : EspStateLabel(state);

        string stateDesc = (mission != null && !agent.IsCaptive && !agent.InTransit)
            ? LocalizeOrRaw(mission.Description)
            : EspStateDescription(state);

        string stateIcon = (mission != null && !agent.IsCaptive && !agent.InTransit && !string.IsNullOrEmpty(mission.Icon))
            ? mission.Icon
            : EspStateIcon(state);

        int currentRisk = -1;
        if (mission != null && !isSelfMission && !agent.IsCaptive && !agent.InTransit && agent.CurrentAssignment != null)
        {
            try { currentRisk = EspRiskLevel(agent.CurrentAssignment.GetMissionRisk()); } catch { currentRisk = EspRiskLevel(mission.RiskFactor); }
        }

        double lvlProgress = double.IsNaN(agent.LvlProgress) || double.IsInfinity(agent.LvlProgress)
            ? 0.0 : Math.Clamp(agent.LvlProgress, 0f, 1f);
        double progress = agent.GetStateProgress();
        double nextProgress = agent.GetStateNextProgress();
        if (double.IsNaN(progress) || double.IsInfinity(progress) || progress < 0) progress = 0.0;
        if (double.IsNaN(nextProgress) || double.IsInfinity(nextProgress) || nextProgress < 0) nextProgress = progress;

        bool canHold = !agent.IsCaptive && agent.CanReceiveOrders() && !isAtHome && !agent.IsSleeping;
        bool canRecall = !agent.IsCaptive && agent.CanReceiveOrders() && !isAtHome;
        bool canCounter = !agent.IsCaptive && agent.CanReceiveOrders() && (!isAtHome || mission?.key != "counter_espionage");
        bool canDismiss = !agent.InTransit;
        bool canNegotiate = agent.IsCaptive && !EspRepulsesTreaties(agent.Alegiance)
            && (agent.GetLocationOwner() == null || !EspRepulsesTreaties(agent.GetLocationOwner()));

        var targetCol = agent.GetTargetColony();
        var targetEmp = agent.GetTargetEmpire() ?? targetCol?.Owner as MajorCivilization;

        // Lo que se pierde al cambiar de orden: cada misión nueva parte de cero (SetMissionType). Las pasivas no tienen largo.
        var asignada = agent.IsCaptive || agent.InTransit ? null : agent.CurrentAssignment;
        int largo = asignada?.MissionTypeLength ?? 0;
        int hechos = largo > 0 ? Math.Max(0, largo - asignada!.remainingTurns) : 0;

        return new EspionageAgentDto(
            Id: agent.ID,
            Name: LocalizeOrRaw(agent.Name),
            PortraitPath: EspPortraitPath(agent.Alegiance.race, agent.PortraitKey),
            Level: agent.AgentLevel,
            LevelProgress: lvlProgress,
            MaintenanceCost: agent.GetMaintenanceCost(),
            OffensiveRating: agent.OffensiveRating(),
            State: stateKey,
            StateLabel: stateLabel,
            StateDescription: stateDesc,
            StateIconPath: stateIcon,
            IsCaptive: agent.IsCaptive,
            InTransit: agent.InTransit,
            IsSleeping: agent.IsSleeping,
            IsInfiltrated: agent.IsInfiltrated,
            CanReceiveOrders: agent.CanReceiveOrders(),
            Eta: agent.IsCaptive ? 0 : agent.GetStateETA(),
            Progress: Math.Clamp(progress, 0.0, 1.0),
            NextProgress: Math.Clamp(nextProgress, 0.0, 1.0),
            RetreatEta: agent.GetRetreatETA(),
            LocationId: agent.GetLocationID(),
            LocationName: EspAgentLocationName(agent),
            LocationOwnerCivId: agent.GetLocationOwner()?.ID,
            IsAtHome: isAtHome,
            LocalAuthorityLogoPath: localAuth?.logo ?? "assets/races/UNKNOWN/logo.png",
            LocalAuthorityColorHex: RaceColorHex(localAuth),
            InfiltratedEmpireId: agent.GetInfiltratedEmpireID(),
            InfiltratedColonyPlanetId: agent.GetInfiltratedColonyID(),
            TargetEmpireId: targetEmp != null && targetEmp.ID != localCiv.ID ? targetEmp.ID : null,
            TargetColonyPlanetId: targetCol?.ColonizedPlanet?.ID,
            CurrentMissionKey: mission?.key,
            CurrentMissionName: mission != null ? LocalizeOrRaw(mission.Name) : null,
            CurrentMissionDescription: mission != null ? LocalizeOrRaw(mission.Description) : null,
            CurrentMissionIconPath: mission?.Icon,
            CurrentMissionRiskLevel: currentRisk,
            CurrentMissionIsSelf: isSelfMission,
            CurrentMissionProvidesInfiltration: mission?.ProvidesInfiltration ?? false,
            CanHold: canHold,
            CanRecall: canRecall,
            CanCounterEspionage: canCounter,
            CanDismiss: canDismiss,
            CanNegotiate: canNegotiate,
            MissionTurns: largo,
            MissionTurnsDone: hechos
        );
    }

    /// Habilitación de una misión (SWFEspionage.FillMissionData) y si puede darse la orden ya (UIStateEspionage.CanGiveOrder).
    /// La usan la consulta (enabled/canStartNow) y espionage_assign_mission, para que acepten lo mismo (#14).
    private static (bool Enabled, bool CanStartNow) EspPuedeIniciar(MajorCivilization localCiv, SpyAgent? selectedAgent,
        MajorCivilization? selectedEmpire, KnownColonyData? selectedColony, MissionType mission, bool hasEligibleEmpires)
    {
        bool isBasicIntel = mission.Effects != null && mission.Effects.Contains(MissionEffect.BasicIntelligence);
        bool isInfiltrateCol = mission.Effects != null && mission.Effects.Contains(MissionEffect.InfiltrateGovernment);
        // Regla exacta de habilitación de SWFEspionage.FillMissionData
        bool enabled = false;
        if (selectedAgent != null && selectedAgent.CanReceiveOrders())
        {
            if (mission.LocationType == MissionLocationType.Empire && hasEligibleEmpires)
            {
                if (isBasicIntel) enabled = true;
                else if (selectedAgent.GetInfiltratedEmpireID() != -1) enabled = true;
            }
            else if (mission.LocationType == MissionLocationType.Colony)
            {
                if (selectedAgent.GetInfiltratedEmpireID() != -1 && isInfiltrateCol) enabled = true;
                else if (selectedAgent.GetInfiltratedColonyID() != -1) enabled = true;
            }
        }

        // Regla exacta de CanGiveOrder de UIStateEspionage
        bool canStartNow = false;
        if (enabled && selectedAgent != null)
        {
            if (mission.LocationType == MissionLocationType.Empire && selectedEmpire != null && mission.ValidTarget(localCiv, selectedEmpire))
            {
                bool alreadyInfiltratedHere = mission.ProvidesInfiltration && selectedAgent.IsInfiltrated
                    && selectedEmpire.ID == selectedAgent.GetInfiltratedEmpireID();
                bool nonInfilMatchesLocation = mission.ProvidesInfiltration
                    || selectedAgent.GetInfiltratedEmpireID() == selectedEmpire.ID;
                canStartNow = !alreadyInfiltratedHere && nonInfilMatchesLocation;
            }
            else if (mission.LocationType == MissionLocationType.Colony && selectedColony?.ColonizedPlanet != null
                && selectedColony.Owner is MajorCivilization colOwner && mission.ValidTarget(localCiv, colOwner))
            {
                bool alreadyInfiltratedHere = mission.ProvidesInfiltration && selectedAgent.IsInfiltrated
                    && selectedColony.ColonizedPlanet.ID == selectedAgent.GetInfiltratedColonyID();
                bool nonInfilMatchesLocation = mission.ProvidesInfiltration
                    || selectedAgent.GetInfiltratedColonyID() == selectedColony.ColonizedPlanet.ID;
                canStartNow = !alreadyInfiltratedHere && nonInfilMatchesLocation;
            }
        }

        return (enabled, canStartNow);
    }

    private static EspionageMissionDto BuildMissionDto(
        MajorCivilization localCiv,
        SpyAgent? selectedAgent,
        MajorCivilization? selectedEmpire,
        KnownColonyData? selectedColony,
        MissionType mission,
        bool hasEligibleEmpires,
        float expMod)
    {
        bool isBasicIntel = mission.Effects != null && mission.Effects.Contains(MissionEffect.BasicIntelligence);
        bool isInfiltrateCol = mission.Effects != null && mission.Effects.Contains(MissionEffect.InfiltrateGovernment);

        float riskFactor = mission.RiskFactor;
        if (selectedAgent != null)
        {
            try
            {
                if (mission.LocationType == MissionLocationType.Empire && selectedEmpire != null)
                    riskFactor = SpyAgent.GetMissionRisk(selectedAgent, new AvailableAssignment(selectedEmpire.ID, mission));
                else if (mission.LocationType == MissionLocationType.Colony && selectedColony?.ColonizedPlanet != null)
                    riskFactor = SpyAgent.GetMissionRisk(selectedAgent, new AvailableAssignment(selectedColony.ColonizedPlanet.ID, mission));
            }
            catch { }
        }

        var (enabled, canStartNow) = EspPuedeIniciar(localCiv, selectedAgent, selectedEmpire, selectedColony, mission, hasEligibleEmpires);

        bool isCurrent = selectedAgent != null && selectedAgent.GetCurrentMission() == mission;
        return new EspionageMissionDto(
            Key: mission.key,
            Name: LocalizeOrRaw(mission.Name),
            Description: LocalizeOrRaw(mission.Description),
            IconPath: mission.Icon ?? string.Empty,
            ThumbnailPath: mission.Thumbnail ?? string.Empty,
            LocationType: mission.LocationType == MissionLocationType.Empire ? "empire" : "colony",
            Length: mission.Length,
            RiskLevel: EspRiskLevel(riskFactor),
            RiskFactor: riskFactor,
            ProvidesInfiltration: mission.ProvidesInfiltration,
            IsBasicIntelligence: isBasicIntel,
            IsInfiltrateColony: isInfiltrateCol,
            ExperienceReward: (int)(mission.ExperienceReward * expMod),
            Enabled: enabled,
            IsCurrentMission: isCurrent,
            CanStartNow: canStartNow,
            NeedsTargetChoice: mission.ProvidesInfiltration
        );
    }

    private static List<EspionageReportDto> BuildEspionageReports(MajorCivilization localCiv)
    {
        var list = new List<EspionageReportDto>();
        if (localCiv.notifications == null) return list;

        var ociosos = new HashSet<int>();
        foreach (var n in localCiv.notifications)
        {
            // El motor anota dos veces al agente sin órdenes
            if (n is NotificationSpyIdle ocioso && !ociosos.Add(ocioso.AgentID)) continue;
            // Los prisioneros tienen su propia pestaña, con su cuenta
            if (n is null or NotificationEnemyAgentCaptive) continue;
            bool isEsp = n.topic == Notification.Topic.Espionage
                || n is IEspionageNotification
                || n is NotificationEspionageReport
                || n is NotificationSpyLost;
            if (!isEsp) continue;

            string desc = string.Empty;
            try { desc = n.GetDescription() ?? string.Empty; } catch { }
            string title = EspCleanReportTitle(LocalizeOrRaw(n.title ?? string.Empty), n);
            if (string.IsNullOrWhiteSpace(desc)) desc = title;
            if (n is NotificationMissionFoiled f) desc = $"{desc} {EspDestinoAgente(localCiv.universe, f.agentID)}".TrimEnd();

            string kind = n switch
            {
                NotificationEspionageReport or NotificationSabotageReport or NotificationRevoltReport => "success",
                NotificationMissionFoiled => "foiled",
                NotificationSpyLost => "lost",
                NotificationSpyRecruited => "recruited",
                NotificationSpyArrived => "arrived",
                NotificationSpyIdle => "idle",
                _ => "info"
            };

            list.Add(new EspionageReportDto(
                Id: n.id,
                Title: title,
                Description: desc,
                Icon: n.icon ?? string.Empty,
                Kind: kind
            ));
        }
        list.Reverse();
        return list;
    }

    /// Qué fue del agente de una misión fallida (la IA lo ejecuta o lo deja prisionero en el mismo turno).
    private static string EspDestinoAgente(Universe? u, int agentId) =>
        (u?.GetLocalPlayerCivilization() as MajorCivilization)?.GetSpyAgents().FirstOrDefault(a => a.ID == agentId) is not { } agente ? "The agent was executed."
            : agente.IsCaptive ? $"{LocalizeOrRaw(agente.Name)} is a prisoner." : "";

    private static string EspAgentLocationName(SpyAgent agent)
    {
        var loc = agent.GetLocation();
        if (loc is MajorCivilization mc) return LocalizeOrRaw(mc.Name);
        if (loc is CelestialBody cb) return LocalizeOrRaw(cb.Name);
        var owner = agent.GetLocationOwner();
        return owner != null ? LocalizeOrRaw(owner.Name) : "Unknown";
    }

    private static string EspPortraitPath(RaceType? race, string? portraitKey)
    {
        if (race == null || string.IsNullOrEmpty(portraitKey))
            return string.Empty;
        string folder = ResolveVoiceAssetFolder(race);
        if (string.IsNullOrEmpty(folder) || folder == "UNKNOWN")
            return string.Empty;
        return $"assets/advisor/{folder}/spy_portrait/{folder}{portraitKey}";
    }

    private static bool EspRepulsesTreaties(MajorCivilization? civ)
    {
        if (civ == null) return false;
        try { return Convert.ToBoolean(civ.GetRacialPerkValue("perk_diplomacy_repulse_treaties")); }
        catch { return false; }
    }

    private static int EspRiskLevel(float riskFactor)
    {
        if (riskFactor < 0f) return -1;
        if (riskFactor < 0.1f) return 0;
        if (riskFactor < 0.208f) return 1;
        if (riskFactor < 0.3f) return 2;
        if (riskFactor < 0.6f) return 3;
        return 4;
    }

    private static string EspStateLabel(SpyState state) => state switch
    {
        SpyState.Training => EspLoc("FE_SPY_IN_TRAINING", "In Training"),
        SpyState.Unassigned => EspLoc("FE_WAITING_ORDERS", "Awaiting Orders"),
        SpyState.Sleeping => EspLoc("FE_SLEEPING", "Holding"),
        SpyState.InTransit => EspLoc("FE_SPY_IN_TRANSIT", "In Transit"),
        SpyState.Captured => EspLoc("FE_CAPTIVE", "Captured"),
        _ => state.ToString()
    };

    private static string EspStateDescription(SpyState state) => state switch
    {
        SpyState.Unassigned => EspLoc("FE_WAITING_ORDERS_DESCRIPTION", "Agent is ready to receive a new assignment."),
        SpyState.Sleeping => EspLoc("FE_SPY_MISSION_HOLD_DESCRIPTION", "Agent is lying low and avoiding detection."),
        SpyState.InTransit => EspLoc("FE_IN_TRANSIT_DESCRIPTION", "Agent is travelling to the assigned destination."),
        SpyState.Captured => EspLoc("FE_CAPTIVE", "Agent has been captured by enemy security."),
        _ => string.Empty
    };

    private static string EspStateIcon(SpyState state) => state switch
    {
        SpyState.Training => "assets/espionage/icon_training.png",
        SpyState.Unassigned => "assets/espionage/icon_idle.png",
        SpyState.Sleeping => "assets/espionage/icon_hide.png",
        SpyState.InTransit => "assets/espionage/icon_travelling.png",
        SpyState.Captured => "assets/espionage/icon_captive.png",
        _ => "assets/espionage/icon_idle.png"
    };

    private static string EspTrainButtonFallback(string key)
    {
        string localized = LocalizeOrRaw(key);
        if (!string.IsNullOrWhiteSpace(localized) && localized != key) return localized;
        return key switch
        {
            "TRAIN_BUTTON_TRAIN_AGENT" => "Train Agent",
            "TRAIN_BUTTON_IN_PROGRESS" => "Training In Progress",
            "TRAIN_BUTTON_NO_CASH" => "Insufficient Credits",
            "TRAIN_BUTTON_NO_SPY_CENTER" => "Spy Center Required",
            "TRAIN_BUTTON_MAX_AGENTS" => "Max Agents Reached",
            _ => key
        };
    }

    private static string EspCleanReportTitle(string rawTitle, Notification n)
    {
        if (!string.IsNullOrWhiteSpace(rawTitle) && !rawTitle.StartsWith("NOTIFICATION_", StringComparison.Ordinal) && !rawTitle.StartsWith("FE_", StringComparison.Ordinal))
            return rawTitle;
        return n switch
        {
            NotificationEspionageReport or NotificationSabotageReport or NotificationRevoltReport => "Mission Succeeded",
            NotificationMissionFoiled => "Mission Foiled",
            NotificationSpyLost => "Agent Lost",
            NotificationSpyRecruited => "Agent Recruited",
            NotificationSpyArrived => "Agent Arrived",
            NotificationSpyIdle => "Agent Needs Orders",
            _ => "Espionage Notice"
        };
    }

    private static string EspLoc(string key, string fallback)
    {
        string txt = LocalizeOrRaw(key);
        if (string.IsNullOrWhiteSpace(txt) || txt == key) return fallback;
        return txt;
    }
}
