using System.Diagnostics;
using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Diplomacy;

namespace MooServer;

// Diplomacia que inicia la IA hacia el jugador local, como en el original:
// - Relationship.OfferDeal empuja un AILock y envía ActionProposeDeal al cliente humano; el cliente abre la audiencia
//   (MessageAudienceFrontend con DealProposalType) y responde con ActionResponseDeal (aceptar o rechazar, sin contraoferta).
//   AIPlayerBase.OnDealAccepted/OnDealRejected liberan el lock y la etapa IA sigue. Cerrar la audiencia sin responder
//   equivale a rechazar (StageAudienceView.CancelCurrentDeal).
// - Las declaraciones de guerra (ActionDeclareWar) y las audiencias simples (ActionSimpleAudience: advertencias,
//   saludos) se muestran sin pedir respuesta y no bloquean la etapa IA.
// Todo paquete que sale del servidor pasa por DrainNetworkPackets, que guarda los de diplomacia (DiploIAGuardar).
// Las propuestas que nacen fuera de la etapa IA (WarnOffSettlement/WarnOffEspionage durante la simulación del turno o
// en una orden del jugador) dejan su lock vivo y se muestran al empezar la etapa IA siguiente, antes de que juegue la IA.
// EndTurn pausa la etapa IA cuando la IA espera respuesta y devuelve la propuesta en EndTurnResult.AiDiplomacy;
// ai_diplomacy_respond la responde, reanuda la etapa IA y termina el turno. Si el jugador llama end_turn sin responder,
// se rechaza (respuesta por defecto del original) y las propuestas siguientes de ese turno se rechazan solas.
//
// Gancho de debug (también trade, gift, demand, threat y warning en vez de 1): MOO_FORCE_AI_OFFER=1 hace que, en el primer fin de turno de cada partida cargada, una IA con contacto
// le ofrezca al jugador un tratado por Relationship.OfferDeal (el camino normal del motor), antes de que juegue la IA.

/// Ítem del trato tal como lo muestra la mesa de negociación del original (SWFAudience: nombre, leyenda e ícono).
public sealed record AiDiplomacyItemDto(
    string Side,          // "offer": lo que entrega la IA (o tratado simétrico); "demand": lo que pide al jugador
    string TypeKey,
    int Param,
    string Label,
    string Legend,
    string Description,
    string Icon,
    bool Symmetric = false       // tratado que firman ambos
);

/// Audiencia que inicia la IA. Kind: "proposal" (espera respuesta), "war_declaration", "simple" o "antaran" (solo GOODBYE).
public sealed record AiDiplomacyDto(
    int Id,
    string Kind,
    int CivId,
    string CivName,
    string LeaderName,
    string ProposalType,
    string EventKey,
    string DialogText,
    string Description,
    bool NeedsResponse,
    List<AiDiplomacyItemDto> Offer,
    List<AiDiplomacyItemDto> Demand,
    F3AudienceState? Audience,
    bool CanCounter = false      // el jugador puede responder con otro trato (ai_diplomacy_counter)
);

/// Resultado de ai_diplomacy_respond: la reacción del líder y el fin de turno (que puede traer otra propuesta).
public sealed record AiDiplomacyAnswerDto(
    int Id,
    bool Accepted,
    string ReactionText,
    F3AudienceState? Audience,
    EndTurnResult Result
);

public sealed partial class GameSession
{
    private Universe? _diploUniverse;
    private int _diploNextId = 1;
    private readonly List<ActionProposeDeal> _diploCola = new();
    private readonly List<AiDiplomacyDto> _diploAvisos = new();
    private (ActionProposeDeal Accion, AiDiplomacyDto Dto)? _diploPendiente;
    private bool _diploAutoRechazar;
    private (HashSet<int> NotifsBefore, GnnTurnSnapshot GnnBefore, bool RevealAll)? _diploContexto;
    private Universe? _diploForzadoUniverse;
    private string? _diploUltimaReaccion;
    private (Universe U, AiDiplomacyAnswerDto Res)? _diploUltimaRespuesta;
    private static readonly List<Packet> _diploSueltos = new();

    private partial bool TryDispatchDiploIA(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "ai_diplomacy_respond":
            {
                var u = RequireUniverse();
                int? id = Program.GetNullableInt(p, "id");
                if (p is not { ValueKind: JsonValueKind.Object } obj || !obj.TryGetProperty("accept", out _))
                    throw new ArgumentException("accept required");
                bool accept = Program.GetBool(p, "accept", false);
                // Repetición de la última respuesta (se perdió la del RPC): el mismo resultado, sin volver a responder
                if (_diploUltimaRespuesta is { } prev && ReferenceEquals(prev.U, u) && prev.Res.Result.Turn == u.turn
                    && (id.HasValue ? id.Value == prev.Res.Id : !DiploIAPendiente(u)))
                {
                    if (prev.Res.Accepted != accept)
                        throw new InvalidOperationException($"Proposal {prev.Res.Id} has already been answered.");
                    result = prev.Res;
                    return true;
                }
                FinPartidaNegarOrden("ai_diplomacy_respond");   // con el fin pendiente solo se admite el reintento de arriba
                if (!DiploIAPendiente(u))
                    throw new InvalidOperationException("There is no AI proposal waiting for an answer.");
                if (id.HasValue && id.Value != _diploPendiente!.Value.Dto.Id)
                    throw new InvalidOperationException($"Proposal {id.Value} is no longer pending.");
                var res = DiploIAResponderConReaccion(accept, Program.GetBool(p, "revealAll", _diploContexto?.RevealAll ?? false));
                _diploUltimaRespuesta = (u, res);
                result = res;
                return true;
            }
            case "ai_diplomacy_pending":
            {
                var u = RequireUniverse();
                result = DiploIAPendiente(u) ? _diploPendiente!.Value.Dto : null;
                return true;
            }
            default:
                result = null;
                return false;
        }
    }

    private bool DiploIAPendiente(Universe u) => _diploPendiente != null && ReferenceEquals(_diploUniverse, u);

    /// Al empezar la etapa IA de un turno nuevo: recoge las propuestas que quedaron con su lock vivo (de la simulación
    /// del turno anterior o de órdenes del jugador) y aplica el gancho MOO_FORCE_AI_OFFER. Si hay alguna, la etapa
    /// empieza bloqueada para mostrarla antes de que juegue la IA (con un lock vivo los planners de la IA no corren).
    private void DiploIAAlIniciarEtapa(Universe u, Server server, MajorCivilization localCiv)
    {
        if (!ReferenceEquals(_diploUniverse, u))
        {
            _diploCola.Clear();
            _diploAvisos.Clear();
            lock (_diploSueltos) _diploSueltos.Clear();   // paquetes de la partida anterior
        }
        _diploUniverse = u;
        _diploPendiente = null;
        _diploAutoRechazar = false;
        _diploContexto = null;
        _diploAvisos.InsertRange(0, PrimerContactoNuevos(u, localCiv));   // contactos de las órdenes del jugador (GameSession.PrimerContacto.cs)
        DiploIAForzarOferta(u);
        DiploIAProcesarSueltos(u, localCiv);
        if (_diploCola.Count > 0 && u.HasAILocks())
            server.SetState(ServerState.AIStageLocked);
    }

    /// Llamado por DrainNetworkPackets: guarda los paquetes de diplomacia antes de que se descarten.
    private static void DiploIAGuardar(List<Packet> paquetes)
    {
        foreach (var pkt in paquetes)
        {
            if (pkt is ActionProposeDeal or ActionDeclareWar or ActionSimpleAudience or ActionAntaranAudience or ActionAntaranAttackEventEnd)
                lock (_diploSueltos) _diploSueltos.Add(pkt);
        }
    }

    /// Pasa los paquetes guardados a la cola de propuestas y a los avisos.
    private void DiploIAProcesarSueltos(Universe u, MajorCivilization localCiv)
    {
        List<Packet> paquetes;
        lock (_diploSueltos)
        {
            paquetes = new List<Packet>(_diploSueltos);
            _diploSueltos.Clear();
        }
        foreach (var pkt in paquetes) DiploIARegistrar(u, localCiv, pkt);
    }

    /// Paquetes que el servidor manda al cliente humano durante la etapa IA (Civilization.SendP2P / Broadcast).
    private void DiploIARegistrar(Universe u, MajorCivilization localCiv, Packet pkt)
    {
        try
        {
            if (Environment.GetEnvironmentVariable("MOO_DIPLOIA_LOG") == "1" && pkt is GameAction ga0)
                Console.Error.WriteLine($"[DiploIA] paquete {ga0.actionType} target={ga0.targetID}");

            switch (pkt)
            {
                case ActionProposeDeal pd:
                {
                    // targetID = relación del jugador con la IA (owner = jugador), como en Relationship.OfferDeal
                    if (u.GetObject(pd.targetID) is Relationship rel && rel.owner?.ID == localCiv.ID
                        && rel.target is MajorCivilization ai && ai.IsAIControlled())
                        _diploCola.Add(pd);
                    break;
                }
                case ActionDeclareWar dw:
                {
                    // targetID = relación de quien declara (owner = IA, target = jugador); el cliente abre la audiencia
                    if (u.GetObject(dw.targetID) is Relationship rel && rel.target?.ID == localCiv.ID
                        && rel.owner is MajorCivilization ai && ai.IsAIControlled()
                        && dw.information != null && dw.information.type != Relationship.WarDeclarationType.INVALID
                        && dw.information.ShowAudienceEvent())
                        _diploAvisos.Add(DiploIADeclaracion(ai, localCiv, rel, dw.information));
                    break;
                }
                case ActionSimpleAudience sa:
                {
                    if (sa.GetMajorCivilizationReceiverID() == localCiv.ID
                        && u.GetCivilizationByID(sa.GetMajorCivilizationSenderID()) is MajorCivilization ai && ai.IsAIControlled()
                        && sa.GetEventKey() != AudienceEvent.EventKey.AUDIENCE_CANCEL)
                        _diploAvisos.Add(DiploIASimple(ai, localCiv, sa));
                    break;
                }
                case ActionAntaranAudience aa when aa.GetTargetCivilizationsID().Contains(localCiv.ID):   // GameSession.Antaranos.cs
                    AntEncolar(u, aa.GetEventKey());
                    break;
                case ActionAntaranAttackEventEnd fin:
                    AntFinDelAtaque(u, localCiv, fin);
                    break;
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[DiploIA] no se pudo registrar {pkt.GetType().Name}: {ex.Message}");
        }
    }

    /// Etapa IA bloqueada: si la IA espera la respuesta del jugador a una propuesta, pausa el turno y la devuelve.
    private EndTurnResult? DiploIAAlBloquear(Universe u, Server server, MajorCivilization localCiv, HashSet<int> notifsBefore,
        GnnTurnSnapshot gnnBefore, Stopwatch sw, bool revealAll)
    {
        while (_diploCola.Count > 0)
        {
            var pd = _diploCola[0];
            _diploCola.RemoveAt(0);
            if (u.GetObject(pd.targetID) is not Relationship rel || rel.target is not MajorCivilization ai || !ai.IsAlive)
                continue;

            if (_diploAutoRechazar)
            {
                DiploIAEjecutarRespuesta(u, server, pd, false);
                continue;
            }

            AiDiplomacyDto dto;
            try { dto = DiploIAPropuesta(ai, localCiv, pd); }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[DiploIA] no se pudo armar la propuesta de {ai.Name}: {ex.Message}; se rechaza");
                DiploIAEjecutarRespuesta(u, server, pd, false);
                continue;
            }
            _diploPendiente = (pd, dto);
            _diploContexto = (notifsBefore, gnnBefore, revealAll);
            Console.Error.WriteLine($"[MooServer] Propuesta de la IA en pausa: {ai.Name} → {pd.dealProposalType} (turno {u.turn})");

            sw.Stop();
            var snapshot = GetGalaxySnapshot(revealAll);
            // La presentación de una raza recién conocida va antes que su propuesta (GameSession.PrimerContacto.cs)
            var avisos = PrimerContactoNuevos(u, localCiv);
            avisos.AddRange(_diploAvisos);
            avisos.Add(dto);
            _diploAvisos.Clear();
            var pausa = new EndTurnResult(
                Turn: u.turn,
                Year: u.CurrentYear,
                ElapsedMs: sw.ElapsedMilliseconds,
                Combats: new List<CombatReportDto>(),
                Notifications: snapshot.Notifications,
                Snapshot: snapshot,
                AiDiplomacy: avisos
            );
            PausaGuardar(u, pausa);   // turn_end repetido devuelve esta misma pausa (GameSession.Pendientes.cs)
            return pausa;
        }
        return null;
    }

    /// Liberación de respaldo (locks de combate o de propuestas que no llegan al jugador): también limpia el registro
    /// de cada IA, para que AIPlayerBase.HasAILock no le impida volver a proponer en los turnos siguientes.
    private static void DiploIALiberarLocks(Universe u)
    {
        u.AILocks?.Clear();
        foreach (var ai in u.AIPlayers)
            ai.locks?.Clear();
    }

    /// Audiencias informativas del turno (declaraciones de guerra y audiencias simples), también las de la simulación.
    /// Las propuestas que llegaron en la simulación quedan en la cola para el inicio de la próxima etapa IA.
    private List<AiDiplomacyDto>? DiploIAAvisosDelTurno()
    {
        try { DiploIAProcesarSueltos(RequireUniverse(), RequireLocalCiv()); } catch { }
        // Primero las presentaciones de los contactos nuevos del turno (GameSession.PrimerContacto.cs)
        try { _diploAvisos.InsertRange(0, PrimerContactoNuevos(RequireUniverse(), RequireLocalCiv())); } catch { }
        if (_diploAvisos.Count == 0) return null;
        var list = new List<AiDiplomacyDto>(_diploAvisos);
        _diploAvisos.Clear();
        return list;
    }

    /// ActionResponseDeal como StageAudienceView.OnResponseDealButton: lo corre el servidor sobre la relación de la IA.
    private void DiploIAEjecutarRespuesta(Universe u, Server server, ActionProposeDeal pd, bool accept)
    {
        if (u.GetObject(pd.targetID) is not Relationship rel || rel.GetInverseRelationship() is not Relationship aiRel) return;
        var aiPlayer = u.GetAIPlayerFor(aiRel.owner);
        int locksAntes = aiPlayer != null && aiPlayer.locks.TryGetValue(rel.owner.ID, out var l0) ? l0.Count : 0;
        try
        {
            var resp = new ActionResponseDeal(aiRel, pd.dealProposalType, Relationship.DealResponseType.GENERIC,
                pd.offer, pd.demand, accept) { senderPlayerID = _localPlayerId };
            server.RunAndBroadcast(resp);
            u.ProcessMessages();
            DrainNetworkPackets();
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[DiploIA] la respuesta a {aiRel.owner.Name} falló: {ex.Message}");
        }

        // Si el motor no liberó este lock (trato ya inválido), se libera igual para que el turno nunca quede trabado
        int locksDespues = aiPlayer != null && aiPlayer.locks.TryGetValue(rel.owner.ID, out var l1) ? l1.Count : 0;
        if (aiPlayer != null && locksDespues > 0 && locksDespues >= locksAntes)
        {
            Console.Error.WriteLine($"[DiploIA] el motor no liberó el lock de {aiRel.owner.Name}; se libera a mano");
            aiPlayer.PopAILock(rel.owner.ID);
        }
        if (server.GetState() == ServerState.AIStageLocked && !u.HasAILocks())
            server.SetState(ServerState.AIStage);
    }

    /// Responde la propuesta pendiente y reanuda la etapa IA. ignorada = end_turn sin responder: las demás propuestas
    /// de este turno se rechazan solas, para que el turno siempre avance.
    private EndTurnResult DiploIAResponder(bool accept, bool ignorada, bool revealAll)
    {
        var u = RequireUniverse();
        var server = RequireServer();
        var localCiv = RequireLocalCiv();
        var (pd, dto) = _diploPendiente!.Value;
        var ctx = _diploContexto!.Value;
        _diploPendiente = null;
        _diploContexto = null;
        if (ignorada) _diploAutoRechazar = true;

        Console.Error.WriteLine($"[MooServer] Respuesta a la propuesta de la IA {dto.CivName} ({dto.ProposalType}): {(accept ? "aceptar" : "rechazar")}{(ignorada ? " (ignorada)" : "")}");
        DiploIAEjecutarRespuesta(u, server, pd, accept);
        _diploUltimaReaccion = ignorada ? null : DiploIAReaccion(u, localCiv, pd, dto, accept);
        return EndTurnEtapaIA(u, server, localCiv, ctx.NotifsBefore, ctx.GnnBefore, Stopwatch.StartNew(), revealAll);
    }

    private AiDiplomacyAnswerDto DiploIAResponderConReaccion(bool accept, bool revealAll)
    {
        var u = RequireUniverse();
        var dto = _diploPendiente!.Value.Dto;
        var result = DiploIAResponder(accept, ignorada: false, revealAll);
        string reaction = string.IsNullOrWhiteSpace(_diploUltimaReaccion) ? (accept ? "Excellent. We are pleased." : "You will regret this.") : _diploUltimaReaccion;
        F3AudienceState? audience = null;
        try { if (u.GetCivilizationByID(dto.CivId) is MajorCivilization ai && ai.IsAlive) audience = F3GetAudienceState(ai.ID, reaction); } catch { }
        return new AiDiplomacyAnswerDto(dto.Id, accept, reaction, audience, result);
    }

    /// Reacción del líder a la respuesta (Relationship.RunAction ResponseDeal en el cliente del jugador), con la
    /// memoria y el tono justo después de aplicar la respuesta, antes de reanudar la etapa IA.
    private static string DiploIAReaccion(Universe u, MajorCivilization localCiv, ActionProposeDeal pd, AiDiplomacyDto dto, bool accept)
    {
        try
        {
            if (u.GetCivilizationByID(dto.CivId) is not MajorCivilization ai) return "";
            var aiRel = ai.GetRelationshipWith(localCiv);
            var reactionType = Relationship.DealResponseReactionType.GENERIC;
            if (pd.dealProposalType == Relationship.DealProposalType.THREATEN_DEMAND)
                reactionType = Relationship.DealResponseReactionType.THREAT;
            else
            {
                // Deal sin universo, como Relationship.WarnOffEspionage: no se registra como objeto del juego
                var deal = new Deal(ai, localCiv);
                deal.AddItems(pd.offer, Deal.ItemSide.Offer);
                deal.AddItems(pd.demand, Deal.ItemSide.Demand);
                int rate = aiRel.GetMemoryTurnRate();
                float tol = aiRel.GetMinWeightTolerance();
                float rej = aiRel.MemoryTargetRejectSimilarDeal(deal, rate);
                float exp = aiRel.MemorySimilarDealExpired(deal, rate);
                float max = Math.Max(rej, exp);
                if (max > 0f && max > tol)
                    reactionType = rej > exp ? Relationship.DealResponseReactionType.HAD_REJECTED : Relationship.DealResponseReactionType.HAD_ACCEPTED;
            }
            var typeKey = reactionType switch
            {
                Relationship.DealResponseReactionType.HAD_ACCEPTED => AudienceEvent.TypeKey.MEMORY_HAD_ACCEPTED,
                Relationship.DealResponseReactionType.HAD_REJECTED => AudienceEvent.TypeKey.MEMORY_HAD_REJECTED,
                Relationship.DealResponseReactionType.THREAT => AudienceEvent.TypeKey.THREAT,
                _ => AudienceEvent.GetTypeKey(aiRel.GetDiplomaticTone())
            };
            var ev = accept ? AudienceEvent.EventKey.AUDIENCE_REACT_TO_PROPOSAL_ACCEPT : AudienceEvent.EventKey.AUDIENCE_REACT_TO_PROPOSAL_DECLINE;
            return DiploIATexto(ai, ev, typeKey, AudienceEvent.ContextKey.DEFAULT).Dialog;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[DiploIA] reacción: {ex.Message}");
            return "";
        }
    }

    /// Saludo con memoria (MessageAudienceFrontend.SetEventContext, AUDIENCE_HELLO): lo que el jugador le hizo pesa más que el tono.
    private static string DiploIASaludo(MajorCivilization ai, MajorCivilization localCiv)
    {
        var aiRel = ai.GetRelationshipWith(localCiv);
        var type = AudienceEvent.GetTypeKey(aiRel.GetDiplomaticTone());
        var ctx = AudienceEvent.ContextKey.DEFAULT;
        int rate = aiRel.GetMemoryTurnRate();
        float disp = aiRel.GetCurrentDisposition();
        var recuerdo = new (AudienceEvent.TypeKey Type, AudienceEvent.ContextKey Ctx, float Peso)[]
        {
            (AudienceEvent.TypeKey.MEMORY_POSITIVE, AudienceEvent.ContextKey.GIFT, aiRel.MemoryTargetGiveGift(rate)),
            (AudienceEvent.TypeKey.MEMORY_POSITIVE, AudienceEvent.ContextKey.HONOR, Math.Max(aiRel.MemoryTargetHonoredDefensivePact(rate), aiRel.MemoryTargetHonoredOffensivePact(rate))),
            (AudienceEvent.TypeKey.MEMORY_NEGATIVE, AudienceEvent.ContextKey.ATTACKED, aiRel.MemoryTargetAttack(rate)),
            (AudienceEvent.TypeKey.MEMORY_NEGATIVE, AudienceEvent.ContextKey.BETRAYED, aiRel.MemoryTargetBetray(rate)),
            (AudienceEvent.TypeKey.MEMORY_NEGATIVE, AudienceEvent.ContextKey.DESTROYER, aiRel.MemoryTargetDestroyOwnerColony(rate)),
            (AudienceEvent.TypeKey.MEMORY_NEGATIVE, AudienceEvent.ContextKey.BIOWEAPONS, aiRel.MemoryTargetUseBioWarfare(rate))
        }.MaxBy(m => m.Peso);
        if (aiRel.TargetIsOathBreaker()) recuerdo = (AudienceEvent.TypeKey.MEMORY_NEGATIVE, AudienceEvent.ContextKey.OATHBREAKER, 0);
        else if (recuerdo.Peso <= 0 || recuerdo.Peso <= aiRel.GetMinWeightTolerance())
            recuerdo = (disp >= 0.5f ? AudienceEvent.TypeKey.MEMORY_POSITIVE : disp < -0.5f ? AudienceEvent.TypeKey.MEMORY_NEGATIVE : type, ctx, 0);
        if (recuerdo.Type == AudienceEvent.TypeKey.MEMORY_POSITIVE && disp >= 0 || recuerdo.Type == AudienceEvent.TypeKey.MEMORY_NEGATIVE && disp < 0)
            (type, ctx) = (recuerdo.Type, recuerdo.Ctx);
        return DiploIAFrase(ai, localCiv, AudienceEvent.EventKey.AUDIENCE_HELLO, type, ctx);
    }

    /// Reacción a la guerra que declara el jugador (Relationship.RunAction DeclareWar en su cliente).
    private static string DiploIAReaccionGuerra(MajorCivilization ai, MajorCivilization localCiv)
    {
        var rel = localCiv.GetRelationshipWith(ai);
        int rate = rel.GetMemoryTurnRate();
        var (type, peso) = new (AudienceEvent.TypeKey, float Peso)[]
        {
            (AudienceEvent.TypeKey.MEMORY_WAS_ATTACKED, Math.Max(rel.MemoryOwnerProvokePreviousWar(rate), rel.MemoryOwnerAttack(rate, includeCurrentTurn: false))),
            (AudienceEvent.TypeKey.MEMORY_DEAL_HISTORY, rel.MemoryHasExpiredDealItems(rate)),
            (AudienceEvent.TypeKey.MEMORY_HAS_DEALS, rel.MemoryOwnerBrokeDealAtCurrentTurn(new[] { typeof(AcceptEmbassy) }))
        }.MaxBy(m => m.Peso);
        if (peso <= 0 || peso <= rel.GetMinWeightTolerance())
            type = AudienceEvent.GetTypeKey(rel.GetInverseRelationship().GetDiplomaticTone());
        return DiploIAFrase(ai, localCiv, AudienceEvent.EventKey.AUDIENCE_REACT_TO_ATTACK, type, AudienceEvent.ContextKey.DECLARATION);
    }

    /// Reacción al tratado que rompe el jugador: la frase que eligió el motor (T_DiplomacyMajorCiv.OnPactBroken). Su paquete se saca de
    /// los guardados: si no, volvería como otra audiencia al terminar el turno.
    private static string DiploIAReaccionRuptura(MajorCivilization ai, MajorCivilization localCiv)
    {
        const AudienceEvent.EventKey ev = AudienceEvent.EventKey.AUDIENCE_REACT_TO_BETRAYAL;
        ActionSimpleAudience? sa;
        bool Suya(Packet p) => p is ActionSimpleAudience a && a.GetEventKey() == ev
            && a.GetMajorCivilizationSenderID() == ai.ID && a.GetMajorCivilizationReceiverID() == localCiv.ID;
        lock (_diploSueltos)
        {
            // Una por cada tratado que cayó con él: se oye la última y las demás se descartan (StageAudienceView.PlayNextMessage)
            sa = (ActionSimpleAudience?)_diploSueltos.LastOrDefault(Suya);
            _diploSueltos.RemoveAll(Suya);
        }
        return DiploIAFrase(ai, localCiv, ev, sa?.GetTypeKey() ?? AudienceEvent.GetTypeKey(ai.GetRelationshipWith(localCiv).GetDiplomaticTone()),
            sa?.GetContextKey() ?? AudienceEvent.ContextKey.DEFAULT);
    }

    /// Las respuestas genéricas alternan entre las dos frases de cada tono (MessageAudienceFrontend.alternativeDealResponse).
    private static bool _diploRespuestaAlterna;

    /// Respuesta a un trato del jugador: MessageAudienceFrontend(sender, target, DealResponseType, Deal, response). Los rechazos con motivo
    /// que ese constructor no distingue (GRUDGE y REBUKED de paz y pactos) quedan, como allí, en la frase del tono.
    private static string DiploIARespuestaTrato(MajorCivilization ai, MajorCivilization localCiv, Relationship.DealResponseType respuesta, bool accepted)
    {
        var ctx = respuesta switch
        {
            Relationship.DealResponseType.CEASE_FIRE or Relationship.DealResponseType.CEASE_FIRE_GLAD
                or Relationship.DealResponseType.CEASE_FIRE_GUARDED => AudienceEvent.ContextKey.PEACE,
            Relationship.DealResponseType.DEFENSIVE_PACT or Relationship.DealResponseType.DEFENSIVE_PACT_GLAD
                or Relationship.DealResponseType.DEFENSIVE_PACT_GUARDED => AudienceEvent.ContextKey.DEFENSE,
            Relationship.DealResponseType.OFFENSIVE_PACT or Relationship.DealResponseType.OFFENSIVE_PACT_GLAD
                or Relationship.DealResponseType.OFFENSIVE_PACT_GUARDED => AudienceEvent.ContextKey.OFFENSE,
            Relationship.DealResponseType.SETTLEMENT_WARNING => AudienceEvent.ContextKey.COLONIZE,
            Relationship.DealResponseType.ESPIONAGE_WARNING => AudienceEvent.ContextKey.SPY,
            Relationship.DealResponseType.GIFT => AudienceEvent.ContextKey.GIFT,
            _ => AudienceEvent.ContextKey.DEFAULT
        };
        var type = AudienceEvent.GetTypeKey(ai.GetRelationshipWith(localCiv).GetDiplomaticTone());
        switch (respuesta)
        {
            case Relationship.DealResponseType.GENERIC_GLAD:
            case Relationship.DealResponseType.CEASE_FIRE_GLAD:
            case Relationship.DealResponseType.DEFENSIVE_PACT_GLAD:
            case Relationship.DealResponseType.OFFENSIVE_PACT_GLAD:
                type = AudienceEvent.TypeKey.MEMORY_GLAD; break;
            case Relationship.DealResponseType.GENERIC_GUARDED:
            case Relationship.DealResponseType.CEASE_FIRE_GUARDED:
            case Relationship.DealResponseType.DEFENSIVE_PACT_GUARDED:
            case Relationship.DealResponseType.OFFENSIVE_PACT_GUARDED:
                type = AudienceEvent.TypeKey.MEMORY_GUARDED; break;
            case Relationship.DealResponseType.GENERIC_REBUKED:
                type = AudienceEvent.TypeKey.MEMORY_REBUKED; break;
            case Relationship.DealResponseType.GENERIC:
                if (_diploRespuestaAlterna) type = Enum.Parse<AudienceEvent.TypeKey>(type + "_2");
                _diploRespuestaAlterna = !_diploRespuestaAlterna;
                break;
        }
        return DiploIAFrase(ai, localCiv, accepted ? AudienceEvent.EventKey.AUDIENCE_ACCEPT : AudienceEvent.EventKey.AUDIENCE_DECLINE, type, ctx);
    }

    // MARK: - Textos de audiencia (AudienceEvent.AudienceEventData, como MessageAudienceFrontend)

    /// Frase del líder; si falta en los textos del juego, la de su tono.
    private static string DiploIAFrase(MajorCivilization ai, MajorCivilization localCiv, AudienceEvent.EventKey ev,
        AudienceEvent.TypeKey type, AudienceEvent.ContextKey ctx)
    {
        string dialog = DiploIATexto(ai, ev, type, ctx).Dialog;
        return dialog.Length > 0 ? dialog : F3GenerateAudienceDialog(ai, localCiv, ev, ai.GetRelationshipWith(localCiv).GetDiplomaticTone().ToString());
    }

    private static (string Dialog, string Description) DiploIATexto(Civilization sender, AudienceEvent.EventKey ev,
        AudienceEvent.TypeKey type, AudienceEvent.ContextKey ctx, Action<AudienceEvent.TextContext>? configurar = null)
    {
        try
        {
            // Una raza de mod habla con los textos de la raza que le da la voz
            var tc = new AudienceEvent.TextContext(ResolveVoiceAssetFolder(sender.race), sender.race.Name);
            configurar?.Invoke(tc);
            var data = new AudienceEvent.AudienceEventData(ev, type, ctx, tc);
            string dialog = data.GetTextContext().GetLocalizatedDialog() ?? "";
            string desc = data.GetTextContext().GetLocalizatedDescription() ?? "";
            if (dialog.StartsWith("Missing string Key") || dialog.StartsWith("TEXT_")) dialog = "";
            RegistrarVozAudiencia(dialog, sender, ev.ToString(), data.GetTypeKey().ToString());   // voz de la frase (GameSession.Voces.cs)
            return (dialog.Trim(), desc.Trim());
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[DiploIA] texto {ev}/{type}/{ctx}: {ex.Message}");
            return ("", "");
        }
    }

    /// MessageAudienceFrontend(sender, target, DealProposalType, Deal): evento, tipo y contexto de la propuesta.
    private AiDiplomacyDto DiploIAPropuesta(MajorCivilization ai, MajorCivilization localCiv, ActionProposeDeal pd)
    {
        var aiRel = ai.GetRelationshipWith(localCiv);
        var ev = AudienceEvent.EventKey.AUDIENCE_PROPOSE_DEAL;
        var type = AudienceEvent.GetTypeKey(aiRel.GetDiplomaticTone());
        var ctx = AudienceEvent.ContextKey.DEFAULT;
        string? count = null;
        string? descKey = null;
        switch (pd.dealProposalType)
        {
            case Relationship.DealProposalType.SETTLEMENT_WARNING:
                ev = AudienceEvent.EventKey.AUDIENCE_WARNING; ctx = AudienceEvent.ContextKey.COLONIZE; break;
            case Relationship.DealProposalType.SETTLEMENT_WARNING_REPEAT:
                ev = AudienceEvent.EventKey.AUDIENCE_WARNING; type = AudienceEvent.TypeKey.MEMORY_REPEAT; ctx = AudienceEvent.ContextKey.COLONIZE; break;
            case Relationship.DealProposalType.ESPIONAGE_WARNING:
            case Relationship.DealProposalType.ESPIONAGE_WARNING_REPEAT:
                ev = AudienceEvent.EventKey.AUDIENCE_WARNING; ctx = AudienceEvent.ContextKey.SPY;
                if (pd.dealProposalType == Relationship.DealProposalType.ESPIONAGE_WARNING_REPEAT) type = AudienceEvent.TypeKey.MEMORY_REPEAT;
                count = pd.demand.OfType<EspionageWarning>().FirstOrDefault()?.GetSpiesDiscoveredCount().ToString();
                break;
            case Relationship.DealProposalType.CEASE_FIRE:
                ev = AudienceEvent.EventKey.AUDIENCE_PEACE; break;
            case Relationship.DealProposalType.CEASE_FIRE_APOLOGIES:
                ev = AudienceEvent.EventKey.AUDIENCE_PEACE; type = AudienceEvent.TypeKey.MEMORY_APOLOGIES; break;
            case Relationship.DealProposalType.CEASE_FIRE_FORGIVING:
                ev = AudienceEvent.EventKey.AUDIENCE_PEACE; type = AudienceEvent.TypeKey.MEMORY_FORGIVING; break;
            case Relationship.DealProposalType.CEASE_FIRE_APOLOGIES_PACT:
                ev = AudienceEvent.EventKey.AUDIENCE_PEACE; type = AudienceEvent.TypeKey.MEMORY_APOLOGIES; ctx = AudienceEvent.ContextKey.PACT; break;
            case Relationship.DealProposalType.CEASE_FIRE_FORGIVING_PACT:
                ev = AudienceEvent.EventKey.AUDIENCE_PEACE; type = AudienceEvent.TypeKey.MEMORY_FORGIVING; ctx = AudienceEvent.ContextKey.PACT; break;
            case Relationship.DealProposalType.OFFENSIVE_PACT:
                ctx = AudienceEvent.ContextKey.OFFENSE; break;
            case Relationship.DealProposalType.DEFENSIVE_PACT:
                ctx = AudienceEvent.ContextKey.DEFENSE; break;
            case Relationship.DealProposalType.DEMAND:
                ctx = AudienceEvent.ContextKey.DEMAND; break;
            case Relationship.DealProposalType.THREATEN_DEMAND:
                ev = AudienceEvent.EventKey.AUDIENCE_THREATEN; type = AudienceEvent.TypeKey.OPPORTUNITY; ctx = AudienceEvent.ContextKey.DEMAND; descKey = "DEMAND"; break;
            case Relationship.DealProposalType.GIFT:
                ctx = AudienceEvent.ContextKey.GIFT; break;
            case Relationship.DealProposalType.GENERIC_FORGIVING:
                type = AudienceEvent.TypeKey.MEMORY_FORGIVING; break;
            case Relationship.DealProposalType.GENERIC_RENEWAL:
                type = AudienceEvent.TypeKey.MEMORY_RENEWAL; break;
        }
        var (dialog, desc) = DiploIATexto(ai, ev, type, ctx, tc =>
        {
            if (count != null) tc.SetCountContext(count);
            if (descKey != null) tc.SetDescriptionKey(descKey);
        });
        if (string.IsNullOrWhiteSpace(dialog))
            dialog = F3GenerateAudienceDialog(ai, localCiv, ev, aiRel.GetDiplomaticTone().ToString());
        // Solo la amenaza lleva aviso (descripción) en la audiencia; en las demás es texto de ayuda del SWF
        if (pd.dealProposalType != Relationship.DealProposalType.THREATEN_DEMAND) desc = "";

        var offer = pd.offer.Select(i => DiploIAItem("offer", i)).ToList();
        var demand = pd.demand.Select(i => DiploIAItem("demand", i)).ToList();
        F3AudienceState? audience = null;
        try { audience = F3GetAudienceState(ai.ID, dialog); } catch { }
        return new AiDiplomacyDto(_diploNextId++, "proposal", ai.ID, LocalizeOrRaw(ai.Name), LocalizeOrRaw(ai.EmperorName),
            pd.dealProposalType.ToString(), ev.ToString(), dialog, desc, true, offer, demand, audience, DmAdmiteContraoferta(pd, aiRel));
    }

    /// MessageAudienceFrontend(sender, target, WarDeclarationInformation).
    private AiDiplomacyDto DiploIADeclaracion(MajorCivilization ai, MajorCivilization localCiv, Relationship aiRel, WarDeclarationInformation info)
    {
        var ev = AudienceEvent.EventKey.AUDIENCE_WAR_DECLARATION;
        var type = AudienceEvent.GetTypeKey(aiRel.GetDiplomaticTone());
        var ctx = AudienceEvent.ContextKey.DEFAULT;
        string? descKey = null;
        var other = aiRel.universe.GetCivilizationByID(info.GetOtherCivilizationID(ai.ID));
        switch (info.type)
        {
            case Relationship.WarDeclarationType.GRUDGE:
            {
                type = AudienceEvent.TypeKey.MEMORY_GRUDGE;
                try
                {
                    var keys = SerializedData<AudienceEvent>.Get(ev.ToString().ToLower()).GetByType(type.ToString()).GetTextKeys().ToArray();
                    for (int i = 0; i < keys.Length; i++)
                    {
                        string text = LocalizeOrRaw(StringEnrichment.Format(keys[i], ai.race.filename.ToUpper()));
                        if (text.Contains(localCiv.Name))
                        {
                            ctx = i switch { 1 => AudienceEvent.ContextKey.GRUDGE_1, 2 => AudienceEvent.ContextKey.GRUDGE_2, 3 => AudienceEvent.ContextKey.GRUDGE_3, _ => AudienceEvent.ContextKey.DEFAULT };
                            break;
                        }
                    }
                }
                catch { }
                break;
            }
            case Relationship.WarDeclarationType.REVENGE:
                type = AudienceEvent.TypeKey.MEMORY_REVENGE; break;
            case Relationship.WarDeclarationType.REVENGE_ATTACKED:
                type = AudienceEvent.TypeKey.MEMORY_REVENGE; ctx = AudienceEvent.ContextKey.ATTACKED; break;
            case Relationship.WarDeclarationType.REVENGE_BETRAYED:
                type = AudienceEvent.TypeKey.MEMORY_REVENGE; ctx = AudienceEvent.ContextKey.BETRAYED; break;
            case Relationship.WarDeclarationType.PACT:
                ctx = AudienceEvent.ContextKey.PACT; descKey = info.GetInstigatorID() == ai.ID ? "INSTIGATOR" : "JOIN"; break;
        }
        var (dialog, desc) = DiploIATexto(ai, ev, type, ctx, tc =>
        {
            if (other != null)
            {
                tc.SetOthersRacesLocalizatedName(new[] { other.race.Name });
                tc.SetOthersRacesFileName(new[] { other.race.filename });
            }
            if (descKey != null) tc.SetDescriptionKey(descKey);
        });
        if (string.IsNullOrWhiteSpace(dialog))
            dialog = F3GenerateAudienceDialog(ai, localCiv, ev, "HOSTILE");
        if (string.IsNullOrWhiteSpace(desc))
            desc = $"You are now at war with the {ai.race.Name}.";
        F3AudienceState? audience = null;
        try { audience = F3GetAudienceState(ai.ID, dialog); } catch { }
        return new AiDiplomacyDto(_diploNextId++, "war_declaration", ai.ID, LocalizeOrRaw(ai.Name), LocalizeOrRaw(ai.EmperorName),
            info.type.ToString(), ev.ToString(), dialog, desc, false, new(), new(), audience);
    }

    /// Últimas palabras del emperador que el jugador acaba de destruir (Civilization.Destroy, solo en el cliente).
    private AiDiplomacyDto DiploIADespedida(MajorCivilization ai, MajorCivilization localCiv)
    {
        const AudienceEvent.EventKey ev = AudienceEvent.EventKey.AUDIENCE_DEFEAT;
        string dialog = DiploIAFrase(ai, localCiv, ev, AudienceEvent.GetTypeKey(ai.GetRelationshipWith(localCiv).GetDiplomaticTone()), AudienceEvent.ContextKey.DEFAULT);
        F3AudienceState? audience = null;
        try { audience = F3GetAudienceState(ai.ID, dialog); } catch { }
        return new AiDiplomacyDto(_diploNextId++, "simple", ai.ID, LocalizeOrRaw(ai.Name), LocalizeOrRaw(ai.EmperorName),
            "DEFAULT", ev.ToString(), dialog, "", false, new(), new(), audience);
    }

    /// Relationship.RunAction ActionSimpleAudience en el cliente del jugador.
    private AiDiplomacyDto DiploIASimple(MajorCivilization ai, MajorCivilization localCiv, ActionSimpleAudience sa)
    {
        var (dialog, desc) = DiploIATexto(ai, sa.GetEventKey(), sa.GetTypeKey(), sa.GetContextKey(), tc =>
        {
            var others = sa.GetLocalizatedOthersRaceName();
            if (others != null) tc.SetOthersRacesLocalizatedName(others);
        });
        if (string.IsNullOrWhiteSpace(dialog))
            dialog = F3GenerateAudienceDialog(ai, localCiv, sa.GetEventKey(), ai.GetRelationshipWith(localCiv).GetDiplomaticTone().ToString());
        F3AudienceState? audience = null;
        try { audience = F3GetAudienceState(ai.ID, dialog); } catch { }
        return new AiDiplomacyDto(_diploNextId++, "simple", ai.ID, LocalizeOrRaw(ai.Name), LocalizeOrRaw(ai.EmperorName),
            sa.GetContextKey().ToString(), sa.GetEventKey().ToString(), dialog, desc, false, new(), new(), audience);
    }

    private AiDiplomacyItemDto DiploIAItem(string side, DealItem item)
    {
        int param = -1;
        try { param = item.GetParameter(); } catch { }
        string legend = "";
        try { legend = item.GetParameterLegend() ?? ""; } catch { }
        if (legend == "-1" || legend == "0" && item is not CreditsPayment) legend = "";
        string desc = "";
        try
        {
            desc = item is TechAppTrade t ? DmEfectoTecnologia(SerializedData<Backend.Research.TechApplication>.ToArray()[t.GetTechAppIndex()], RequireLocalCiv())
                : DmDescripcion(item);
        }
        catch { }
        return new AiDiplomacyItemDto(side, F3DealItemTypeKey(item), param, F3DealItemDisplayName(item), legend, desc, item.icon ?? "", item.isSymmetric);
    }

    // MARK: - Gancho de debug MOO_FORCE_AI_OFFER=1

    /// Una IA con contacto ofrece al jugador un tratado disponible (o la paz si están en guerra) por Relationship.OfferDeal,
    /// que empuja el AILock y manda ActionProposeDeal igual que T_DiplomacyMajorCiv.SendStrategicPacts.
    private void DiploIAForzarOferta(Universe u)
    {
        string? modo = Environment.GetEnvironmentVariable("MOO_FORCE_AI_OFFER");
        if (string.IsNullOrEmpty(modo) || ReferenceEquals(_diploForzadoUniverse, u)) return;
        _diploForzadoUniverse = u;
        var localCiv = RequireLocalCiv();
        foreach (var ai in u.MajorCivilizations.Where(c => c.ID != localCiv.ID && c.IsAlive && c.IsAIControlled() && c.HasRelationshipWith(localCiv)))
        {
            var aiRel = ai.GetRelationshipWith(localCiv);
            if (modo != "1")
            {
                if (aiRel.IsAtWar || DiploIATratoForzado(modo, ai, localCiv, aiRel) is not { } forzado) continue;
                Console.Error.WriteLine($"[MooServer] MOO_FORCE_AI_OFFER={modo}: {ai.Name} en el turno {u.turn}.");
                aiRel.OfferDeal(forzado.Tipo, forzado.Trato);
                return;
            }
            DealItem? item = null;
            var proposalType = Relationship.DealProposalType.GENERIC;
            if (aiRel.IsAtWar) { item = new CeaseFire(); proposalType = Relationship.DealProposalType.CEASE_FIRE; }
            else
            {
                foreach (var cand in new DealItem[] { new AcceptEmbassy(ai, localCiv), new TradeTreaty(ai, localCiv), new ResearchTreaty(ai, localCiv), new NonAggressionPact(), new OpenBorders() })
                {
                    if (cand.IsAvailable(aiRel) && cand.IsAvailable(aiRel.GetInverseRelationship())) { item = cand; break; }
                }
            }
            if (item == null) continue;
            var deal = new Deal(ai, localCiv);
            if (!deal.TryToAddItem(aiRel, item, Deal.ItemSide.Offer)) continue;
            Console.Error.WriteLine($"[MooServer] MOO_FORCE_AI_OFFER=1: {ai.Name} ofrece {F3DealItemDisplayName(item)} en el turno {u.turn}.");
            aiRel.OfferDeal(proposalType, deal);
            return;
        }
        Console.Error.WriteLine("[MooServer] MOO_FORCE_AI_OFFER=1: ninguna IA tiene un tratado disponible para ofrecer.");
    }

    /// Los demás modos del gancho: trade (créditos o tecnología por créditos), gift, demand, threat y warning.
    private static (Relationship.DealProposalType Tipo, Deal Trato)? DiploIATratoForzado(string modo, MajorCivilization ai, MajorCivilization localCiv, Relationship aiRel)
    {
        var trato = new Deal(ai, localCiv);
        int bc(MajorCivilization c, int max) => Math.Clamp(CreditsPayment.GetAvailableQuantity(c), 1, max);
        switch (modo)
        {
            case "trade":
            {
                var app = aiRel.GetOwnerTechnologyApplicationToShare().FirstOrDefault();
                if (app == null || !trato.TryToAddItem(aiRel, new TechAppTrade(app), Deal.ItemSide.Offer)) return null;
                return trato.TryToAddItem(aiRel, new CreditsPayment(bc(localCiv, 60)), Deal.ItemSide.Demand) ? (Relationship.DealProposalType.GENERIC, trato) : null;
            }
            case "gift":
                return trato.TryToAddItem(aiRel, new CreditsPayment(bc(ai, 50)), Deal.ItemSide.Offer) ? (Relationship.DealProposalType.GIFT, trato) : null;
            case "demand":
            case "threat":
                return trato.TryToAddItem(aiRel, new CreditsPayment(bc(localCiv, 40)), Deal.ItemSide.Demand)
                    ? (modo == "threat" ? Relationship.DealProposalType.THREATEN_DEMAND : Relationship.DealProposalType.DEMAND, trato) : null;
            case "warning":
                return trato.TryToAddItem(aiRel, new SettlementWarning(), Deal.ItemSide.Demand) ? (Relationship.DealProposalType.SETTLEMENT_WARNING, trato) : null;
            default:
                return null;
        }
    }
}
