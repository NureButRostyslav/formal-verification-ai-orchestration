/*
 * orchestrator_v2.pml -- corrected orchestration logic.
 *
 *   F1 attempt ids: every request/result/verdict/timer carries the attempt id, events of a
 *      superseded attempt are ignored;
 *   F2 per-step status (WAIT / VAL / DONE) instead of a counter, events are accepted only
 *      in the state where they are expected (stale timeouts are harmless);
 *   F3 budgets: MAX_RETRY timeouts and MAX_REV revisions per step, then FAILED (escalation);
 *      the remaining budget is the variant of the revise loop;
 *   F4 idempotency key for the side-effecting tool call, so a retry cannot publish twice;
 *   F5 the validator is called asynchronously and every outgoing queue is sized for the
 *      maximal number of outstanding requests, so the event loop never blocks.
 */

#ifndef IN_CAP
#define IN_CAP    2
#endif
#ifndef MAX_RETRY
#define MAX_RETRY 1      /* timeout retries per step */
#endif
#ifndef MAX_REV
#define MAX_REV   1      /* revisions per step */
#endif
#ifndef RQ_CAP
#define RQ_CAP    3      /* = 1 + MAX_RETRY + MAX_REV: total dispatches per step */
#endif
#define VQ_CAP    K      /* at most one validation per step in flight */
#define TQ_CAP    2      /* = 1 + MAX_PUB */
#define MAX_PUB   1
#define MAX_PLAN  1

#include "common.pml"

#define S_IDLE 0
#define S_WAIT 1         /* waiting for the result of the current attempt */
#define S_VAL  2         /* the current result is being validated */
#define S_DONE 3         /* the current result is accepted */

inline dispatch(i) {
  CHECK_REDISPATCH(i);                       /* S1 */
  cur_att[i]++; st[i] = S_WAIT;
  rq[i]!REQ, cur_att[i];
  armed[i] = true; tatt[i] = cur_att[i]
}

inline publish() {
  phase = P_PUBLISH;
  CHECK_READY;                               /* S3 */
  pub_att++;
  tool_q!PUBLISH, 1;                         /* idempotency key of this report */
  armed[PUB] = true; tatt[PUB] = pub_att
}

proctype Orchestrator() {
  mtype ev; byte s, a, i;
  byte st[K];                                /* per-step status */
  byte retries[K], revs[K];
  byte pub_retries = 0, plan_retries = 0, pub_att = 0;
  bool all_done;

  plan_q!PLAN_REQ;
  do
  :: phase >= P_DONE -> break
  :: else ->
     atomic {
       inbox?ev, s, a ->
       if
       :: ev == PLAN_OK && phase == P_PLAN ->
            phase = P_RESEARCH;
            for (i : 0 .. K-1) { dispatch(i) }
       :: ev == PLAN_BAD && phase == P_PLAN ->
            if
            :: plan_retries < MAX_PLAN -> plan_retries++; plan_q!PLAN_REQ
            :: else -> phase = P_FAILED
            fi
       :: ev == RESULT && st[s] == S_WAIT && a == cur_att[s] ->
            armed[s] = false; st[s] = S_VAL;
            in_hand[s] = true;
            CHECK_FRESH(s, a);               /* S2 */
            vq!VREQ, s, a                    /* asynchronous request */
       :: ev == V_OK && st[s] == S_VAL && a == cur_att[s] ->
            st[s] = S_DONE;
            all_done = true;
            for (i : 0 .. K-1) { all_done = all_done && (st[i] == S_DONE) }
            if
            :: all_done -> publish()
            :: else -> skip
            fi
       :: ev == V_BAD && st[s] == S_VAL && a == cur_att[s] ->
            in_hand[s] = false;
            if
            :: revs[s] < MAX_REV -> revs[s]++; dispatch(s)
            :: else -> phase = P_FAILED      /* budget exhausted: escalate */
            fi
       :: ev == TIMEOUT && s < K && st[s] == S_WAIT && a == cur_att[s] ->
            if
            :: retries[s] < MAX_RETRY -> retries[s]++; dispatch(s)
            :: else -> phase = P_FAILED
            fi
       :: ev == TIMEOUT && s == PUB && phase == P_PUBLISH && a == pub_att ->
            if
            :: pub_retries < MAX_PUB -> pub_retries++; publish()
            :: else -> phase = P_FAILED
            fi
       :: ev == ACK && phase == P_PUBLISH ->
            armed[PUB] = false; phase = P_DONE
       :: else -> skip                       /* stale or duplicate event: ignore */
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
