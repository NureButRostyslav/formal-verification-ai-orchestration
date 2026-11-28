/*
 * orchestrator_v1.pml -- "naive" orchestration logic (design decisions that are easy to
 * write on the first attempt). Expected to violate several properties.
 *
 *   - completion is tracked by COUNTING accepted verdicts;
 *   - every incoming result is forwarded to the validator, no attempt check;
 *   - a timeout always triggers a retry (the timer is cancelled on a result, but a timeout
 *     that has already been queued is still handled);
 *   - a rejected result is revised again and again (no revision budget);
 *   - the validator is called synchronously from the event loop (rendezvous channel);
 *   - publishing is retried after a timeout without an idempotency key.
 */

#ifndef IN_CAP
#define IN_CAP    2      /* orchestrator inbox capacity */
#endif
#define RQ_CAP    3
#define VQ_CAP    0      /* validator called synchronously (rendezvous) */
#define TQ_CAP    2
#ifndef MAX_RETRY
#define MAX_RETRY 1      /* timeout retries per step */
#endif
#define MAX_PUB   1      /* publish retries */
#define MAX_PLAN  1      /* re-planning attempts */

#include "common.pml"

inline dispatch(i) {
  CHECK_REDISPATCH(i);                       /* S1 */
  GHOST(cur_att[i]++);                       /* v1 has no attempt ids: observer only */
  rq[i]!REQ, cur_att[i];
  armed[i] = true; tatt[i] = cur_att[i]
}

inline publish() {
  phase = P_PUBLISH;
  CHECK_READY;                               /* S3 */
  tool_q!PUBLISH, 0;                         /* no idempotency key */
  armed[PUB] = true; tatt[PUB] = 0
}

proctype Orchestrator() {
  mtype ev; byte s, a, i;
  byte accepted = 0;                         /* number of accepted verdicts */
  byte retries[K];
  byte pub_retries = 0, plan_retries = 0;

  plan_q!PLAN_REQ;
  do
  :: phase >= P_DONE -> break
  :: else ->
     atomic {
       inbox?ev, s, a ->
       if
       :: ev == PLAN_OK ->
            phase = P_RESEARCH;
            for (i : 0 .. K-1) { dispatch(i) }
       :: ev == PLAN_BAD ->
            if
            :: plan_retries < MAX_PLAN -> plan_retries++; plan_q!PLAN_REQ
            :: else -> phase = P_FAILED
            fi
       :: ev == RESULT ->
            armed[s] = false;                /* cancel the step timer */
            in_hand[s] = true;
            CHECK_FRESH(s, a);               /* S2 */
            vq!VREQ, s, a                    /* synchronous call to the validator */
       :: ev == V_OK ->
            accepted++;
            if
            :: accepted == K -> publish()
            :: else -> skip
            fi
       :: ev == V_BAD ->
            in_hand[s] = false;
            dispatch(s)                      /* revise: no limit */
       :: ev == TIMEOUT && s < K ->
            if
            :: retries[s] < MAX_RETRY -> retries[s]++; dispatch(s)
            :: else -> phase = P_FAILED
            fi
       :: ev == TIMEOUT && s == PUB ->
            if
            :: pub_retries < MAX_PUB -> pub_retries++; publish()
            :: else -> phase = P_FAILED
            fi
       :: ev == ACK ->
            armed[PUB] = false; phase = P_DONE
       fi
     }
  od;
end_drain:                                    /* terminal phase: drain late events */
  do
  :: inbox?ev, s, a
  od
}

init {
  byte i;
  atomic {
    run Orchestrator(); run Planner(); run Validator(); run Tool(); run Clock();
    for (i : 0 .. K-1) { run Researcher(i) }
  }
}
