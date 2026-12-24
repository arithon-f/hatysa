using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Notifications;

namespace MooServer;

// Votación del Consejo Galáctico: pausa EndTurn en ServerState.PostTurn cuando le toca votar al jugador local,
// expone el RPC council_vote para registrar el voto y cerrar el turno, y mantiene el respaldo automático si el
// jugador no vota antes del siguiente fin de turno.

public sealed record CouncilCandidateDto(
    int CivId,
    string Name,
    string EmperorName,
    string RaceKey,
    string RaceAssetFolder,
    string ColorHex,
    string LogoPath,
    string BigPortraitPath,
    int Population,
    int Votes,
    bool Pledged = false   // el jugador le prometió su voto (VotePact): votar otra cosa rompe el pacto
);

public sealed record CouncilVoterDto(
    int CivId,
    string Name,
    string EmperorName,
    string RaceKey,
    string RaceAssetFolder,
    string ColorHex,
    string LogoPath,
    string BigPortraitPath,
    bool IsMajor,
    bool IsLocal,
    int Population,
    int Votes,
    bool HasVoted,
    int? ChoiceCivId,
    string GestureRace = "",   // raza cuyos gestos y voz usa (la de origen en una raza de un mod): extracted/consejo/<raza>
    CouncilSpeechDto? Speech = null   // cómo emite su voto; null si todavía no vota o es independiente
);

/// Gesto (self, generic o abstain), voz (ruta en el índice de audio) con su retardo en segundos, y la frase.
public sealed record CouncilSpeechDto(string Gesture, string Clip, double Delay, string Text);

public sealed record CouncilElectionDto(
    int CouncilId,
    int Turn,
    bool IsFirstElection,
    string Title,
    string Description,
    CouncilCandidateDto CandidateA,
    CouncilCandidateDto CandidateB,
    int TotalVotes,
    int VotesNeeded,
    int LocalCivId,
    int LocalVotes,
    string LocalName,
    string LocalEmperorName,
    string LocalRaceAssetFolder,
    string LocalColorHex,
    string LocalBigPortraitPath,
    int IndependentVotesA,
    int IndependentVotesB,
    int IndependentVotesAbstain,
    List<CouncilVoterDto> AiVoters,
    List<CouncilVoterDto> Members
);

public sealed record CouncilVoteResultDto(
    int CouncilId,
    int? LocalChoiceCivId,
    int TotalVotes,
    int VotesNeeded,
    int CandidateAVotes,
    int CandidateBVotes,
    int AbstainVotes,
    CouncilCandidateDto? Winner,
    bool VictoryAchieved,
    bool PlayerWonGame,
    string ResultTitle,
    string ResultSubtitle,
    string? VictoryTitle,
    string? VictoryDescription,
    string? VictoryBanner,
    List<CouncilVoterDto> VotersForA,
    List<CouncilVoterDto> VotersForB,
    List<CouncilVoterDto> Abstainers,
    int Turn,
    int Year,
    List<CombatReportDto> Combats,
    List<NotificationDto> Notifications,
    GalaxySnapshot Snapshot,
    List<MpBattleDto>? Battles,
    List<MpGalaxyEventDto>? GalaxyEvents,
    MpResearchCompletedDto? ResearchCompleted,
    GnnBroadcastDto? Gnn = null,   // la emisión GNN del turno que cerró el voto (antes se perdía)
    List<LeaderPopupDto>? LeaderPopups = null,   // popups de líderes del turno que cerró el voto
    List<AiDiplomacyDto>? AiDiplomacy = null,   // audiencias informativas de la IA del cierre (antes quedaban para el turno siguiente)
    EndGameDto? EndGame = null,   // popup de victoria diplomática (o de lo que ocurrió en el cierre); GameSession.FinPartida.cs
    List<CivDestroyedDto>? CivsDestroyed = null
);

public sealed partial class GameSession
{
    private Universe? _pendingCouncilUniverse;
    private HashSet<int>? _pendingCouncilNotifsBefore;
    private bool _pendingCouncilRevealAll;
    private GnnTurnSnapshot? _pendingCouncilGnnBefore;
    private Universe? _forcedCouncilUniverse;
    // Último voto registrado: una repetición idéntica (respuesta perdida) devuelve este resultado sin volver a votar
    private (Universe U, int CouncilId, int? CandidateCivId, bool Abstain, bool Fallback, CouncilVoteResultDto Res)? _consejoUltimoVoto;

    private partial bool TryDispatchConsejo(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "council_vote":
            {
                int? candidateCivId = Program.GetNullableInt(p, "candidateCivId");
                bool abstain = Program.GetBool(p, "abstain", false);
                bool fallback = Program.GetBool(p, "fallback", false);
                bool revealAll = Program.GetBool(p, "revealAll", _pendingCouncilRevealAll);
                int? councilId = Program.GetNullableInt(p, "councilId");
                var u = RequireUniverse();
                if (!ConsejoPendiente(u, RequireServer()) && _consejoUltimoVoto is { } prev && ReferenceEquals(prev.U, u)
                    && prev.Res.Turn == u.turn && (councilId ?? prev.CouncilId) == prev.CouncilId)
                {
                    if (prev.CandidateCivId != candidateCivId || prev.Abstain != abstain || prev.Fallback != fallback)
                        throw new InvalidOperationException("The vote for this election has already been recorded.");
                    result = prev.Res;
                    return true;
                }
                FinPartidaNegarOrden("council_vote");   // con el fin pendiente solo se admite el reintento de arriba
                result = CouncilVote(candidateCivId, abstain, fallback, revealAll);
                _consejoUltimoVoto = (u, ((CouncilVoteResultDto)result).CouncilId, candidateCivId, abstain, fallback, (CouncilVoteResultDto)result);
                return true;
            }
            default:
                result = null;
                return false;
        }
    }

    /// Elección esperando el voto del jugador (ServerFinishTurn dejó el servidor en PostTurn).
    private static bool ConsejoPendiente(Universe u, Server server) =>
        server.GetState() == ServerState.PostTurn && u.galacticCouncil is { candidateA: not null, candidateB: not null };

    /// end_turn durante la elección: el cierre por voto de respaldo, con la forma de un fin de turno.
    private static EndTurnResult ConsejoComoFinDeTurno(CouncilVoteResultDto r) => new(
        Turn: r.Turn,
        Year: r.Year,
        ElapsedMs: 0,
        Combats: r.Combats,
        Notifications: r.Notifications,
        Snapshot: r.Snapshot,
        Battles: r.Battles,
        GalaxyEvents: r.GalaxyEvents,
        ResearchCompleted: r.ResearchCompleted,
        Gnn: r.Gnn,
        AiDiplomacy: r.AiDiplomacy,
        LeaderPopups: r.LeaderPopups,
        EndGame: r.EndGame,
        CivsDestroyed: r.CivsDestroyed);

    /// Antes de iniciar un fin de turno: resuelve cualquier elección pendiente con el respaldo automático,
    /// limpia la elección anterior (como Universe.SetPlayerTurnComplete) y aplica el gancho MOO_FORCE_COUNCIL=1.
    private void ConsejoAntesDeFinDeTurno(Universe u, Server server, MajorCivilization localCiv)
    {
        if (server.GetState() == ServerState.PostTurn && u.galacticCouncil != null)
        {
            ResolverConsejoRespaldo(u, server, localCiv);
        }

        u.galacticCouncil?.ClearElection();
        _pendingCouncilNotifsBefore = null;
        _pendingCouncilGnnBefore = null;
        _pendingCouncilUniverse = null;

        // Gancho de debug solo para pruebas: fuerza una elección por el camino oficial del motor.
        if (Environment.GetEnvironmentVariable("MOO_FORCE_COUNCIL") == "1"
            && !ReferenceEquals(_forcedCouncilUniverse, u)
            && u.galacticCouncil != null
            && u.galacticCouncil.IsValid())
        {
            _forcedCouncilUniverse = u;
            var gc = u.galacticCouncil;
            gc.lastVoteDate = -1;
            gc.timeSinceQuorum = GalacticCouncil.DELAY_AFTER_LAST_CONTACT;
            GalacticCouncil.EARLIEST_ALLOWED_COUNCIL = 0;
            GalacticCouncil.FORCE_FORMATION_TURN = 1;
            Console.Error.WriteLine($"[MooServer] MOO_FORCE_COUNCIL=1: forzando elección del Consejo en el turno {u.turn}.");
        }
    }

    /// Llamado cuando ServerFinishTurn deja el servidor en PostTurn esperando el voto del jugador local.
    /// Devuelve los datos de la elección para mostrar en pantalla, o null si se resolvió por respaldo.
    private CouncilElectionDto? ConsejoAlPausarTurno(
        Universe u, Server server, MajorCivilization localCiv, HashSet<int> notifsBefore, bool revealAll,
        GnnTurnSnapshot? gnnBefore = null)
    {
        var gc = u.galacticCouncil;
        if (gc == null) return null;

        bool localDebeVotar = gc.candidateA != null
            && gc.candidateB != null
            && gc.councilMembers.Contains(localCiv)
            && !gc.electionResults.ContainsKey(localCiv);

        if (!localDebeVotar)
        {
            ResolverConsejoRespaldo(u, server, localCiv);
            return null;
        }

        _pendingCouncilUniverse = u;
        _pendingCouncilNotifsBefore = notifsBefore;
        _pendingCouncilGnnBefore = gnnBefore;
        _pendingCouncilRevealAll = revealAll;
        Console.Error.WriteLine($"[MooServer] Galactic Council election paused for local vote: {gc.candidateA!.Name} vs {gc.candidateB!.Name}");
        return BuildCouncilElectionDto(u, gc, localCiv);
    }

    /// Comportamiento de respaldo: si es candidato vota por sí mismo; si no, se abstiene, y cierra el turno.
    private void ResolverConsejoRespaldo(Universe u, Server server, MajorCivilization localCiv)
    {
        var gc = u.galacticCouncil;
        if (gc == null) return;

        if (!gc.electionResults.ContainsKey(localCiv))
        {
            Civilization? choice = gc.candidateA == localCiv || gc.candidateB == localCiv ? localCiv : null;
            Console.Error.WriteLine($"[MooServer] Galactic Council fallback vote: {(choice == null ? "abstain" : choice.Name)}");
            server.RunAndBroadcast(new ActionCouncilVote(localCiv, choice, gc) { senderPlayerID = _localPlayerId });
            DrainNetworkPackets();
        }

        var st = server.GetState();
        if (st == ServerState.PostTurnComplete || (st != ServerState.PlayersStage && st != ServerState.PostTurn))
        {
            u.ServerFinishTurn();
        }
        u.ProcessMessages();
        DrainNetworkPackets();
        ColaRellenarTodas();
    }

    public CouncilVoteResultDto CouncilVote(int? candidateCivId, bool abstain, bool fallback, bool revealAll)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var gc = u.galacticCouncil;

        if (server.GetState() != ServerState.PostTurn || gc == null || gc.candidateA == null || gc.candidateB == null)
            throw new InvalidOperationException("There is no Galactic Council election waiting for a vote.");

        var candA = gc.candidateA;
        var candB = gc.candidateB;

        MajorCivilization? choice;
        if (fallback)
        {
            choice = (candA == localCiv || candB == localCiv) ? localCiv : null;
        }
        else if (abstain || !candidateCivId.HasValue || candidateCivId.Value <= 0)
        {
            choice = null;
        }
        else if (candidateCivId.Value == candA.ID)
        {
            choice = candA;
        }
        else if (candidateCivId.Value == candB.ID)
        {
            choice = candB;
        }
        else
        {
            throw new ArgumentException($"Candidate {candidateCivId.Value} is not running in this election.");
        }

        FinPartidaForzarVotosConsejo(u, server, gc, localCiv);   // solo pruebas (GameSession.FinPartida.cs)
        Console.Error.WriteLine($"[MooServer] Galactic Council local vote: {localCiv.Name} -> {(choice == null ? "abstain" : choice.Name)}");
        server.RunAndBroadcast(new ActionCouncilVote(localCiv, choice, gc) { senderPlayerID = _localPlayerId });
        u.ProcessMessages();
        DrainNetworkPackets();

        // Construir el escrutinio antes de avanzar la simulación del turno siguiente
        int totalVotes = gc.TotalVotes();
        int votesNeeded = gc.VotesNeededToWin();
        int votesA = 0, votesB = 0, votesAbstain = 0;
        var votersForA = new List<CouncilVoterDto>();
        var votersForB = new List<CouncilVoterDto>();
        var abstainers = new List<CouncilVoterDto>();

        foreach (var member in gc.councilMembers)
        {
            if (member == null) continue;
            bool hasVoted = gc.electionResults.TryGetValue(member, out var vote);
            int voteVal = hasVoted ? vote.voteValue : gc.GetMemberVotes(member);
            int? memberChoiceId = hasVoted ? vote.choice?.ID : null;
            var voterDto = BuildCouncilVoterDto(gc, member, localCiv, hasVoted, memberChoiceId, voteVal);

            if (hasVoted && vote.choice == candA)
            {
                votesA += voteVal;
                votersForA.Add(voterDto);
            }
            else if (hasVoted && vote.choice == candB)
            {
                votesB += voteVal;
                votersForB.Add(voterDto);
            }
            else
            {
                votesAbstain += voteVal;
                abstainers.Add(voterDto);
            }
        }

        votersForA.Sort((x, y) => y.Votes != x.Votes ? y.Votes.CompareTo(x.Votes) : string.CompareOrdinal(x.Name, y.Name));
        votersForB.Sort((x, y) => y.Votes != x.Votes ? y.Votes.CompareTo(x.Votes) : string.CompareOrdinal(x.Name, y.Name));
        abstainers.Sort((x, y) => y.Votes != x.Votes ? y.Votes.CompareTo(x.Votes) : string.CompareOrdinal(x.Name, y.Name));

        MajorCivilization? winner = null;
        if (votesA >= votesNeeded) winner = candA;
        else if (votesB >= votesNeeded) winner = candB;

        CouncilCandidateDto? winnerDto = winner != null ? BuildCouncilCandidateDto(gc, winner) : null;
        bool victoryAchieved = winner != null;
        bool playerWonGame = winner != null && winner.ID == localCiv.ID;

        string resultTitle;
        string resultSubtitle;
        string? victoryTitle = null;
        string? victoryDescription = null;
        string? victoryBanner = null;

        if (winner != null)
        {
            resultTitle = winner.Name;
            resultSubtitle = CouncilLoc("FE_CHANCELLOR_ELECTED", "Chancellor Elected");
            string racePrefix = (winner.race?.filename ?? "").ToUpperInvariant();
            victoryTitle = CouncilLoc($"{racePrefix}_VICTORY_TITLE", $"{winner.Name} Victory");
            victoryDescription = CouncilLoc($"{racePrefix}_VICTORY_DIPLOMATIC_DESCRIPTION", "");
            victoryBanner = "assets/popup_headers/victory_diplomatic.png";
        }
        else
        {
            resultTitle = CouncilLoc("FE_UNDECIDED", "UNDECIDED");
            resultSubtitle = CouncilLoc("FE_NOBODY_WON", "Nobody Won");
        }

        // Completar el fin de turno exactamente como Server.Tick() en PostTurnComplete
        var st = server.GetState();
        if (st == ServerState.PostTurnComplete || (st != ServerState.PlayersStage && st != ServerState.PostTurn))
        {
            u.ServerFinishTurn();
        }
        u.ProcessMessages();
        DrainNetworkPackets();
        ColaRellenarTodas();
        VicRegistrarTurno();   // cronología de Path to Victory (GameSession.Victoria.cs)

        var notifsBefore = ReferenceEquals(_pendingCouncilUniverse, u) && _pendingCouncilNotifsBefore != null
            ? _pendingCouncilNotifsBefore
            : new HashSet<int>();
        var gnnBefore = ReferenceEquals(_pendingCouncilUniverse, u) ? _pendingCouncilGnnBefore : null;
        _pendingCouncilNotifsBefore = null;
        _pendingCouncilGnnBefore = null;
        _pendingCouncilUniverse = null;

        var combats = MpCombatReports(u, localCiv);
        var fin = FinPartidaCerrarTurno(u, localCiv);   // GameSession.FinPartida.cs
        var snapshot = GetGalaxySnapshot(revealAll);
        var battles = MpBattles(u, localCiv);
        var galaxyEvents = MpGalaxyEvents(u, localCiv, battles);
        var newResearch = (localCiv.notifications ?? new())
            .OfType<NotificationResearchCompleted>()
            .LastOrDefault(n => n.show && !notifsBefore.Contains(n.id) && !HallEsPropio(n));

        return new CouncilVoteResultDto(
            CouncilId: gc.ID,
            LocalChoiceCivId: choice?.ID,
            TotalVotes: totalVotes,
            VotesNeeded: votesNeeded,
            CandidateAVotes: votesA,
            CandidateBVotes: votesB,
            AbstainVotes: votesAbstain,
            Winner: winnerDto,
            VictoryAchieved: victoryAchieved,
            PlayerWonGame: playerWonGame,
            ResultTitle: resultTitle,
            ResultSubtitle: resultSubtitle,
            VictoryTitle: victoryTitle,
            VictoryDescription: victoryDescription,
            VictoryBanner: victoryBanner,
            VotersForA: votersForA,
            VotersForB: votersForB,
            Abstainers: abstainers,
            Turn: u.turn,
            Year: u.CurrentYear,
            Combats: combats,
            Notifications: snapshot.Notifications,
            Snapshot: snapshot,
            Battles: battles,
            GalaxyEvents: galaxyEvents,
            ResearchCompleted: newResearch != null ? MpResearchCompleted(newResearch.id) : null,
            Gnn: gnnBefore != null ? GnnDespuesDeFinDeTurno(u, localCiv, gnnBefore, notifsBefore) : null,
            LeaderPopups: LdPopupsDelTurno(),
            AiDiplomacy: DiploIAAvisosDelTurno(),
            EndGame: fin.EndGame,
            CivsDestroyed: fin.Destroyed
        );
    }

    private CouncilElectionDto BuildCouncilElectionDto(Universe u, GalacticCouncil gc, MajorCivilization localCiv)
    {
        var candA = gc.candidateA!;
        var candB = gc.candidateB!;

        int indA = 0, indB = 0, indAbstain = 0;
        foreach (var member in gc.councilMembers)
        {
            if (member is not IndependentCivilization) continue;
            if (!gc.electionResults.TryGetValue(member, out var vote)) continue;
            if (vote.choice == candA) indA += vote.voteValue;
            else if (vote.choice == candB) indB += vote.voteValue;
            else indAbstain += vote.voteValue;
        }

        // Orden de votación de la IA: igual que StageGalacticCouncilView.PlaceEmperors (orden de electionResults)
        var aiVoters = new List<CouncilVoterDto>();
        foreach (var kv in gc.electionResults)
        {
            if (kv.Key is not MajorCivilization) continue;
            if (kv.Key.ID == localCiv.ID) continue;
            aiVoters.Add(BuildCouncilVoterDto(gc, kv.Key, localCiv, hasVoted: true, kv.Value.choice?.ID, kv.Value.voteValue));
        }

        var members = new List<CouncilVoterDto>();
        foreach (var member in gc.councilMembers)
        {
            if (member == null) continue;
            bool hasVoted = gc.electionResults.TryGetValue(member, out var vote);
            int voteVal = hasVoted ? vote.voteValue : gc.GetMemberVotes(member);
            members.Add(BuildCouncilVoterDto(gc, member, localCiv, hasVoted, hasVoted ? vote.choice?.ID : null, voteVal));
        }

        string localFolder = ResolveRaceAssetFolder(localCiv.race);
        return new CouncilElectionDto(
            CouncilId: gc.ID,
            Turn: u.turn,
            IsFirstElection: gc.lastVoteDate == -1,
            Title: CouncilLoc("FE_GALACTIC_COUNCIL", "Galactic Council"),
            Description: gc.lastVoteDate == -1 ? CouncilLoc("GALACTIC_COUNCIL_CREATION_DESCRIPTION", "") : CouncilLoc("FE_GALACTIC_COUNCIL_DESCRIPTION", ""),
            CandidateA: BuildCouncilCandidateDto(gc, candA, localCiv),
            CandidateB: BuildCouncilCandidateDto(gc, candB, localCiv),
            TotalVotes: gc.TotalVotes(),
            VotesNeeded: gc.VotesNeededToWin(),
            LocalCivId: localCiv.ID,
            LocalVotes: gc.GetMemberVotes(localCiv),
            LocalName: LocalizeOrRaw(localCiv.Name ?? ""),
            LocalEmperorName: LocalizeOrRaw(localCiv.EmperorName ?? ""),
            LocalRaceAssetFolder: localFolder,
            LocalColorHex: RaceColorHex(localCiv.race),
            LocalBigPortraitPath: $"assets/races/{localFolder}/thumbnail_big.png",
            IndependentVotesA: indA,
            IndependentVotesB: indB,
            IndependentVotesAbstain: indAbstain,
            AiVoters: aiVoters,
            Members: members
        );
    }

    private static CouncilCandidateDto BuildCouncilCandidateDto(GalacticCouncil gc, MajorCivilization civ, MajorCivilization? voter = null)
    {
        string folder = ResolveRaceAssetFolder(civ.race);
        return new CouncilCandidateDto(
            CivId: civ.ID,
            Name: LocalizeOrRaw(civ.Name ?? ""),
            EmperorName: LocalizeOrRaw(civ.EmperorName ?? ""),
            RaceKey: civ.race?.key ?? "",
            RaceAssetFolder: folder,
            ColorHex: RaceColorHex(civ.race),
            LogoPath: civ.race?.logo ?? $"assets/races/{folder}/logo.png",
            BigPortraitPath: $"assets/races/{folder}/thumbnail_big.png",
            Population: (int)civ.GetTotalPopulation(),
            Votes: gc.GetMemberVotes(civ),
            // La misma consulta de GalacticCouncil.AnnounceVote
            Pledged: voter != null && civ.GetRelationshipWith(voter)?.GetActiveDealItems<Backend.Diplomacy.VotePact>(voter.ID).Any() == true
        );
    }

    private static CouncilVoterDto BuildCouncilVoterDto(
        GalacticCouncil gc, Civilization civ, MajorCivilization localCiv, bool hasVoted, int? choiceCivId, int voteVal)
    {
        string folder = ResolveRaceAssetFolder(civ.race);
        return new CouncilVoterDto(
            CivId: civ.ID,
            Name: LocalizeOrRaw(civ.Name ?? ""),
            EmperorName: LocalizeOrRaw(civ.EmperorName ?? ""),
            RaceKey: civ.race?.key ?? "",
            RaceAssetFolder: folder,
            ColorHex: RaceColorHex(civ.race),
            LogoPath: civ.race?.logo ?? $"assets/races/{folder}/logo.png",
            BigPortraitPath: $"assets/races/{folder}/thumbnail_big.png",
            IsMajor: civ is MajorCivilization,
            IsLocal: civ.ID == localCiv.ID,
            Population: (int)civ.GetTotalPopulation(),
            Votes: voteVal,
            HasVoted: hasVoted,
            ChoiceCivId: choiceCivId,
            GestureRace: ResolveVoiceAssetFolder(civ.race).ToLowerInvariant(),
            Speech: hasVoted && civ is MajorCivilization ? VozConsejo(civ, choiceCivId) : null
        );
    }

    /// EmperorController.PlayVote y Speak con /DiplomacyView/CouncilVoterAnimations.
    private static CouncilSpeechDto? VozConsejo(Civilization civ, int? choiceCivId)
    {
        string race = ResolveVoiceAssetFolder(civ.race);
        if (!Directory.Exists($"{MooPaths.Extracted}/audio/emperors/{race.ToLowerInvariant()}")) return null;
        var (gesto, archivo, frase) = choiceCivId == null ? ("abstain", "83 - Cast Vote - Abstain", 2)
            // La frase del Terran nombra a los suyos: una raza de un mod que usa su voz se vota con la neutra
            : choiceCivId == civ.ID && !(race == "TERRAN" && !race.Equals(ResolveRaceAssetFolder(civ.race), StringComparison.OrdinalIgnoreCase)) ? ("self", "80 - Cast Vote - Self", 0)
            : ("generic", "82 - Cast Vote - Other Generic", 1);
        string sonido = "17 Galactic Council/" + archivo;
        return new CouncilSpeechDto(gesto, $"emperors/{race}/{sonido}".ToLowerInvariant(), RetardoVoz(race, sonido), _frasesConsejo.GetValueOrDefault(race)?[frase] ?? "");
    }

    /// Lo que dice cada voz: [por sí mismo, por otro, se abstiene]. El juego no trae estos textos (las claves VOTING_* de su YAML
    /// no existen en Localization) y aquí no se incluyen; sin este archivo se oye la voz sin la cita.
    private static readonly string FrasesConsejo = MooPaths.Extracted + "/frases_consejo.json";
    private static readonly Dictionary<string, string[]> _frasesConsejo = File.Exists(FrasesConsejo)
        ? JsonSerializer.Deserialize<Dictionary<string, string[]>>(File.ReadAllText(FrasesConsejo))! : new();

    private static string CouncilLoc(string key, string fallback)
    {
        try
        {
            var t = Localization.Get().GetText(key);
            if (!string.IsNullOrWhiteSpace(t) && t != key) return t;
        }
        catch { }
        return fallback;
    }
}
