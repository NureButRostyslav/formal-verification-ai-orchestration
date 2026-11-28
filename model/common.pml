/*
 * common.pml -- declarations, environment model and properties shared by v1 and v2.
 * Individual research project "Formal verification of AI-agent orchestration systems".
 *
 * Abstraction rules used in this model:
 *   R1  every agent / tool is a process; its internals (LLM) are not modelled;
 *   R2  an LLM output is reduced to a finite domain (plan ok/bad, verdict OK/BAD);
 *   R3  environment faults are nondeterministic choices: a research result may be lost,
 *       a tool call may fail, a tool acknowledgement may be lost;
 *   R4  time is abstracted away: an armed timer may fire at ANY moment (over-approximation
 *       of every real timeout value), so "late" results are just results that arrive after
 *       the timer has fired;
 *   R5  unbounded loops are bounded by explicit budgets (v2) -- v1 has no revision budget.
 * The orchestrator itself is NOT abstracted: it is the object of verification.
 */

#ifndef K
#define K 2                     /* number of plan steps = parallel research tasks */
#endif
#define PUB K                   /* pseudo step id used by the publish timer and ACK */

mtype = { PLAN_REQ, PLAN_OK, PLAN_BAD, REQ, RESULT, VREQ, V_OK, V_BAD, PUBLISH, ACK, TIMEOUT };

/* workflow phases */
#define P_PLAN     0
#define P_RESEARCH 1
#define P_PUBLISH  2
#define P_DONE     3
#define P_FAILED   4

chan inbox   = [IN_CAP] of { mtype, byte, byte };   /* orchestrator event queue: (event, step, attempt) */
chan plan_q  = [1]      of { mtype };               /* planning requests */
chan rq[K]   = [RQ_CAP] of { mtype, byte };         /* research requests: (REQ, attempt) */
chan vq      = [VQ_CAP] of { mtype, byte, byte };   /* validation requests: (VREQ, step, attempt) */
chan tool_q  = [TQ_CAP] of { mtype, byte };         /* tool calls: (PUBLISH, idempotency key) */

byte phase = P_PLAN;

/* orchestrator timers: one per step plus one for publishing (armed flag, owning attempt) */
bool armed[K+1];
byte tatt[K+1];

/* attempt counter: real control state in v2, observer-only (ghost) state in v1 */
byte cur_att[K];

/* observer (ghost) variables: written for the properties only, never read by control logic */
bool in_hand[K];          /* a result of step i is in hand and has not been rejected */
byte acc_att[K];       /* latest attempt of step i accepted by the validator */
byte side_effects;     /* publications actually performed by the external tool */

#ifdef NOGHOST
#define GHOST(x) skip
#else
#define GHOST(x) x
#endif

/* ---------- property instrumentation (each property is checked in its own run) ---------- */

#if K == 1
#define ALL_CUR_ACCEPTED (cur_att[0] > 0 && acc_att[0] == cur_att[0])
#elif K == 2
#define ALL_CUR_ACCEPTED (cur_att[0] > 0 && acc_att[0] == cur_att[0] && \
                          cur_att[1] > 0 && acc_att[1] == cur_att[1])
#else
#define ALL_CUR_ACCEPTED (cur_att[0] > 0 && acc_att[0] == cur_att[0] && \
                          cur_att[1] > 0 && acc_att[1] == cur_att[1] && \
                          cur_att[2] > 0 && acc_att[2] == cur_att[2])
#endif

#ifdef CHECK_S1      /* S1: a research task whose result is in hand is never re-launched */
#define CHECK_REDISPATCH(i) assert(!in_hand[i])
#else
#define CHECK_REDISPATCH(i) skip
#endif

#ifdef CHECK_S2      /* S2: a result of a superseded attempt is never sent to the validator */
#define CHECK_FRESH(s, a) assert(a == cur_att[s])
#else
#define CHECK_FRESH(s, a) skip
#endif

#ifdef CHECK_S3      /* S3: publish only when the latest result of every step is accepted */
#define CHECK_READY assert(ALL_CUR_ACCEPTED)
#else
#define CHECK_READY skip
#endif

/* LTL properties (selected with pan -N <name>) */
ltl S4 { [] (side_effects <= 1) }                               /* at most one publication      */
ltl C1 { [] ((phase == P_DONE) -> (side_effects == 1)) }        /* DONE => published exactly once */
ltl L1 { <> ((phase == P_DONE) || (phase == P_FAILED)) }        /* the workflow terminates      */
ltl R1 { [] (phase != P_DONE) }      /* expected to be violated: witness that DONE is reachable   */
ltl R2 { [] (phase != P_FAILED) }    /* expected to be violated: witness that FAILED is reachable */
ltl X1 { [] ((phase == P_FAILED) -> (side_effects == 0)) }      /* NOT guaranteed (lost ack)    */

/* ---------- environment model ---------- */

/* Planner Agent: returns a usable plan or a malformed one (LLM output abstracted to 2 values) */
proctype Planner() {
end_pl:
  do
  :: atomic { plan_q?PLAN_REQ ->
       if
       :: inbox!PLAN_OK, 0, 0
       :: inbox!PLAN_BAD, 0, 0
       fi }
  od
}

/* Research Agent together with its network: the result is delivered (maybe after the
   timer has already fired) or lost. The decision is taken before the send, so a full
   inbox delays the result instead of forcing its loss. */
proctype Researcher(byte id) {
  byte a;
end_rs:
  do
  :: atomic { rq[id]?REQ, a ->
       if
       :: true -> inbox!RESULT, id, a
       :: true -> skip                          /* result lost */
       fi }
  od
}

/* Validator Agent (LLM judge): its verdict is NOT determined by the model.
   Judging takes time, so receiving a request and answering it are separate steps:
   other events may arrive (and fill the inbox) while the validator is busy. */
proctype Validator() {
  byte s, a;
end_va:
  do
  :: vq?VREQ, s, a ->
     if
     :: atomic { inbox!V_OK, s, a; acc_att[s] = a }
     :: inbox!V_BAD, s, a
     fi
  od
}

/* External tool with a side effect ("publish the report").
   Supports idempotency keys: a repeated call with the same non-zero key has no second effect.
   A call may fail before any effect, or its acknowledgement may be lost. */
proctype Tool() {
  byte key, last_key = 0;
end_tl:
  do
  :: atomic { tool_q?PUBLISH, key ->
       if
       :: true ->                                /* the call reaches the service */
          if
          :: (key != 0 && key == last_key) -> skip   /* duplicate request: no second effect */
          :: else -> side_effects++; last_key = key
          fi;
          if
          :: true -> inbox!ACK, PUB, key
          :: true -> skip                        /* acknowledgement lost */
          fi
       :: true -> skip                           /* call failed, no effect */
       fi }
  od
}

/* Timers: an armed timer may fire at any moment while it is armed */
#define FIRE(i) :: atomic { (armed[i] && nfull(inbox)) -> armed[i] = false; inbox!TIMEOUT, i, tatt[i] }

proctype Clock() {
end_ck:
  do
  FIRE(PUB)
  FIRE(0)
#if K > 1
  FIRE(1)
#endif
#if K > 2
  FIRE(2)
#endif
  od
}
