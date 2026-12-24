using System.Diagnostics;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Diplomacy;
using Backend.Settlements;
using Backend.Research;

namespace MooServer;

/// Respuesta de diplomacy_request_audience: con Accepted = false, el título y el texto del popup del original.
public sealed record AudienceRequestDto(bool Accepted, string Title, string Message);

// Audiencia pedida por el jugador (SWFDiplomacy + T_DiplomacyMajorCiv.RequestAudience), cierre de la audiencia por parte
// de la IA (AUDIENCE_END_SESSION) y contraoferta a una propuesta de la IA.
public sealed partial class GameSession
{
    private (Universe U, AiDiplomacyAnswerDto Res)? _diploUltimaContra;

    private partial bool TryDispatchDiploMesa(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "diplomacy_request_audience":
                result = DmPedirAudiencia(Program.GetRequiredInt(p, "targetCivId"));
                return true;
            case "ai_diplomacy_counter":
                result = DmContraoferta(Program.GetRequiredInt(p, "id"), p);
                return true;
            default:
                result = null;
                return false;
        }
    }

    private AudienceRequestDto DmPedirAudiencia(int targetCivId)
    {
        var u = RequireUniverse();
        var localCiv = RequireLocalCiv();
        if (u.GetCivilizationByID(targetCivId) is not MajorCivilization ai || ai.ID == localCiv.ID || !localCiv.HasRelationshipWith(ai) || !ai.IsAlive)
            throw new InvalidOperationException("No diplomatic contact with that civilization.");
        var aiRel = ai.GetRelationshipWith(localCiv);
        // Una IA cansada no recibe al jugador, salvo que haya pacto de no agresión
        if (!aiRel.IsOwnerFatiguedAgainstTarget() || aiRel.GetActiveDealItems<NonAggressionPact>().Any())
            return new AudienceRequestDto(true, "", "");
        string lider = LocalizeOrRaw(ai.EmperorName);
        string Texto(string key) => MpPlain(MpRich(StringEnrichment.Format(LocalizeOrRaw(key), lider)));
        return new AudienceRequestDto(false, Texto("POPUP_AUDIENCE_REJECTED_TITLE"), Texto("POPUP_AUDIENCE_REJECTED_DESCRIPTION"));
    }

    /// La IA termina la audiencia tras responder (OnRejectDeal/OnAcceptDeal → AUDIENCE_END_SESSION). El paquete se saca de los
    /// guardados: si no, su frase aparecería como otra audiencia al terminar el turno. null si la audiencia sigue.
    private string? DmCierreDeAudiencia(MajorCivilization ai, MajorCivilization localCiv)
    {
        bool Es(Packet pkt) => pkt is ActionSimpleAudience sa && sa.GetEventKey() == AudienceEvent.EventKey.AUDIENCE_END_SESSION
            && sa.GetMajorCivilizationSenderID() == ai.ID && sa.GetMajorCivilizationReceiverID() == localCiv.ID;
        lock (_diploSueltos)
        {
            if (_diploSueltos.RemoveAll(Es) == 0) return null;
        }
        return DiploIATexto(ai, AudienceEvent.EventKey.AUDIENCE_END_SESSION, AudienceEvent.TypeKey.MEMORY_HANG_UP, AudienceEvent.ContextKey.DEFAULT).Dialog;
    }

    /// Regalos, amenazas y advertencias no se negocian; una IA cansada rechazaría cualquier trato sin evaluarlo.
    private static bool DmAdmiteContraoferta(ActionProposeDeal pd, Relationship aiRel) =>
        !aiRel.IsOwnerFatiguedAgainstTarget() && pd.dealProposalType is not (Relationship.DealProposalType.GIFT
            or Relationship.DealProposalType.THREATEN_DEMAND
            or Relationship.DealProposalType.SETTLEMENT_WARNING or Relationship.DealProposalType.SETTLEMENT_WARNING_REPEAT
            or Relationship.DealProposalType.ESPIONAGE_WARNING or Relationship.DealProposalType.ESPIONAGE_WARNING_REPEAT);

    /// Contraoferta: la IA evalúa el trato del jugador con las reglas de siempre antes de seguir su etapa. Si lo acepta, su
    /// propuesta queda retirada (sin contar como rechazo); si no, se rechaza como con DECLINE. Después sigue el turno.
    private AiDiplomacyAnswerDto DmContraoferta(int id, JsonElement? p)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        if (_diploUltimaContra is { } prev && ReferenceEquals(prev.U, u) && prev.Res.Id == id && prev.Res.Result.Turn == u.turn)
            return prev.Res;   // reintento: se perdió la respuesta anterior
        FinPartidaNegarOrden("ai_diplomacy_counter");
        if (!DiploIAPendiente(u) || _diploPendiente!.Value.Dto.Id != id)
            throw new InvalidOperationException($"Proposal {id} is no longer pending.");
        var (pd, dto) = _diploPendiente!.Value;
        if (u.GetCivilizationByID(dto.CivId) is not MajorCivilization ai || !ai.IsAlive)
            throw new InvalidOperationException("That civilization no longer exists.");
        var rel = localCiv.GetRelationshipWith(ai);
        var aiRel = rel.GetInverseRelationship();
        if (!DmAdmiteContraoferta(pd, aiRel))
            throw new InvalidOperationException("This proposal can only be accepted or refused.");

        var deal = F3BuildDeal(localCiv, ai, rel, aiRel, p, requireItems: true);   // valida antes de tocar nada
        var ctx = _diploContexto!.Value;
        var res = F3ExecuteDealProposal(server, localCiv, ai, aiRel, deal);

        _diploPendiente = null;
        _diploContexto = null;
        if (res.Accepted)
        {
            u.GetAIPlayerFor(ai)?.PopAILock(localCiv.ID);
            if (server.GetState() == ServerState.AIStageLocked && !u.HasAILocks()) server.SetState(ServerState.AIStage);
        }
        else DiploIAEjecutarRespuesta(u, server, pd, false);
        Console.Error.WriteLine($"[MooServer] Contraoferta a {dto.CivName} ({dto.ProposalType}): {(res.Accepted ? "aceptada" : "rechazada")}");

        var turno = EndTurnEtapaIA(u, server, localCiv, ctx.NotifsBefore, ctx.GnnBefore, Stopwatch.StartNew(), Program.GetBool(p, "revealAll", ctx.RevealAll));
        F3AudienceState? audience = null;
        try { if (ai.IsAlive) audience = F3GetAudienceState(ai.ID, res.ResponseText); } catch { }
        var answer = new AiDiplomacyAnswerDto(dto.Id, res.Accepted, res.ResponseText, audience, turno);
        _diploUltimaContra = (u, answer);
        return answer;
    }

    /// Descripción del ítem sin las marcas de íconos («%Credits(…)») que traen los tratados comerciales.
    private static string DmDescripcion(DealItem item)
    {
        string d = MpPlain(MpRich(LocalizeOrRaw(item.GetDealItemDescription()))).Replace("Billion Credits", "BC");
        d = System.Text.RegularExpressions.Regex.Replace(d, @"\s*\n\s*| {2,}", " ").Replace("( ", "(").Replace(" )", ")").Trim();
        return System.Text.RegularExpressions.Regex.Replace(d, @"\((-?[\d.,]+ BC)\)", "$1");
    }

    /// Por qué faltan los tratados entre dos razas (Relationship.GetAllPropositions, perk_diplomacy_repulse_treaties); vacío si no faltan.
    private static string DmMotivoRepulsivo(MajorCivilization localCiv, MajorCivilization other) =>
        (bool)localCiv.GetRacialPerkValue("perk_diplomacy_repulse_treaties") ? "Your race is Repulsive"
        : (bool)other.GetRacialPerkValue("perk_diplomacy_repulse_treaties") ? "Their race is Repulsive" : "";

    /// Colonias que se pueden pedir u ofrecer; de las ajenas, solo las que el jugador conoce (SWFAudience).
    private static Colony[] DmColonias(Relationship giverRel, bool ajenas) =>
        ajenas ? giverRel.GetInverseRelationship().GetTargetTradeableColonies() : giverRel.GetOwnerTradeableColonies();

    /// El juego deja poner en la mesa una tecnología o colonia que nadie tiene y luego rechaza el trato entero.
    private static void DmExigirPropio(DealItem item, Relationship giverRel, bool ajeno)
    {
        bool ok = item switch
        {
            TechAppTrade t => giverRel.GetOwnerTechnologyApplicationToShare().Any(a => a.key == SerializedData<TechApplication>.ToArray()[t.GetTechAppIndex()].key),
            GiveColony g => DmColonias(giverRel, ajeno).Any(c => c.ID == g.colonyID),
            _ => true
        };
        if (!ok) throw new InvalidOperationException($"{F3DealItemDisplayName(item)}: that can't be traded.");
    }

    /// Qué es una tecnología en pocas palabras: «Research building», «Military ship module».
    private static string DmClaseTecnologia(TechApplication app)
    {
        string tipo = app.type switch
        {
            TechApplication.TYPE_STRUCTURE => "building",
            TechApplication.TYPE_SHIPHULL => "ship",
            TechApplication.TYPE_COLONYPROJECT => "colony project",
            TechApplication.TYPE_PLANETDEFENSE => "structure",
            TechApplication.TYPE_TECHACHIEVEMENT => "achievement",
            _ => "ship module"
        };
        var tag = (app.tags ?? Array.Empty<TechApplication.ApplicationTags>()).FirstOrDefault(t => t != TechApplication.ApplicationTags.None);
        string s = tag == TechApplication.ApplicationTags.None ? tipo : $"{tag} {tipo}";
        return char.ToUpperInvariant(s[0]) + s[1..];
    }

    private static readonly Dictionary<string, string> _dmEfectos = new();

    /// Lo que hace una tecnología, en una línea, para la mesa de negociación. No depende de la raza (el aviso de naves mejorables va en
    /// otra línea), y calcularlo revisa todos sus diseños: se guarda.
    private static string DmEfectoTecnologia(TechApplication app, Civilization civ)
    {
        if (_dmEfectos.TryGetValue(app.key, out var guardado)) return guardado;
        string desc = "";
        try { desc = LocalizeOrRaw(F3TechAppDescription(app, civ)); } catch { }
        if (string.IsNullOrWhiteSpace(desc)) desc = LocalizeOrRaw(app.description);
        desc = MpPlain(MpRich(desc));
        int nl = desc.IndexOf('\n');
        // Donde había un ícono quedan dos espacios
        return _dmEfectos[app.key] = System.Text.RegularExpressions.Regex.Replace(nl > 0 ? desc[..nl] : desc, " {2,}", " ").Trim();
    }

    /// ¿Aceptaría un trato en que el jugador solo pide? La cuenta de T_DiplomacyMajorCiv.EvaluateDemand, sin sus consecuencias.
    private static bool DmAceptariaDemanda(MajorCivilization ai, MajorCivilization localCiv, List<DealItem> demand)
    {
        var aiRel = ai.GetRelationshipWith(localCiv);
        if (ai.universe.GetAIPlayerFor(ai) is not AI.AIPlayer jugador || aiRel.IsOwnerFatiguedAgainstTarget() || !demand.All(i => i.IsAvailable(aiRel)))
            return false;
        var colonias = demand.OfType<GiveColony>().ToList();
        if (colonias.Count > 1 || colonias.Count == 1 && ai.universe.GetObject(colonias[0].colonyID) is Colony c
            && c.ColonizedPlanet.GetStar().GetColonies(ai).Count() > 1)
            return false;
        var tarea = jugador.diplomacyPlanner.GetDiplomacyMajorCivTask(localCiv);
        return tarea.EvaluateValueOffer(demand) + tarea.EvaluateFearValue() >= tarea.EvaluateValueDemand(demand);
    }
}
