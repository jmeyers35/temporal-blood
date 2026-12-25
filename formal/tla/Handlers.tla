--------------------------- MODULE Handlers ---------------------------
EXTENDS Integers, Sequences, FiniteSets

CONSTANT Amounts
VARIABLES amount, firedAt, task, turn, writes, completions, query, pc
vars == <<amount, firedAt, task, turn, writes, completions, query, pc>>
Inbox == 1..2
LastTask == IF 3 \in {firedAt[i] : i \in Inbox} THEN 3 ELSE 2

\* Two accepted Counter.reserve updates. Each reaches one sleep in task 1.
Init ==
    /\ amount \in [Inbox -> (Amounts \cup {-1})]
    /\ firedAt \in {<<2,2>>, <<2,3>>, <<3,2>>}
    /\ task = 1 /\ turn = 1
    /\ writes = <<>> /\ completions = <<>>
    /\ query = [view |-> <<>>, balance |-> 5] /\ pc = "dispatch"

\* Workflow.saved_state after run_handler has cleared the previous local copy.
SavedState(t, i) ==
    LET visible == {k \in DOMAIN writes :
            writes[k].through < t \/ (writes[k].through = t /\ writes[k].turn < i)}
        last == CHOOSE k \in visible : \A j \in visible : j <= k
    IN IF visible = {} THEN 5 ELSE writes[last].value

RunHandler ==
    LET resume == firedAt[turn] = task
        success == amount[turn] >= 0
        change == IF task = 1 THEN amount[turn] ELSE 1
        value == SavedState(task, turn) + change
        snapshot == [through |-> task, turn |-> turn, value |-> value]
        result == [index |-> turn, visibleAt |-> task,
                   value |-> IF success THEN value ELSE "declined"]
    IN /\ pc = "dispatch"
       /\ writes' = IF task = 1 \/ (resume /\ success)
                     THEN Append(writes, snapshot) ELSE writes
       /\ completions' = IF resume THEN Append(completions, result) ELSE completions
       /\ turn' = turn + 1
       /\ pc' = IF turn = 2 THEN "recorded" ELSE "dispatch"
       /\ UNCHANGED <<amount, firedAt, task, query>>

\* Standalone count query on a recorded prefix with an optional undelivered add(2).
\* The suffix starts at WorkflowTaskCompleted (7), then has timer starts
\* (17) or update responses (43). Signal (26) has no following activation.
TrimPendingInput(events) ==
    LET commands == {k \in DOMAIN events : events[k] \in {7,17,41,43}}
        through == CHOOSE k \in commands : \A j \in commands : j <= k
    IN SubSeq(events, 1, through)

Recorded == IF task = 1 THEN <<7,41,41,17,17>>
            ELSE IF firedAt = <<2,2>> THEN <<7,43,43>> ELSE <<7,43>>

Project ==
    /\ pc = "recorded"
    /\ \E suffix \in (IF task = LastTask THEN {<<>>, <<26>>} ELSE {<<>>}) :
        LET view == TrimPendingInput(Recorded \o suffix)
            signal == \E k \in DOMAIN view : view[k] = 26
        IN query' = [view |-> view, balance |-> SavedState(task, 3) + IF signal THEN 2 ELSE 0]
    /\ pc' = "queried"
    /\ UNCHANGED <<amount, firedAt, task, turn, writes, completions>>

NextTask ==
    /\ pc = "queried" /\ task < LastTask
    /\ task' = task + 1 /\ turn' = 1 /\ pc' = "dispatch"
    /\ UNCHANGED <<amount, firedAt, writes, completions, query>>
Done == pc = "queried" /\ task = LastTask /\ UNCHANGED vars
Next == RunHandler \/ Project \/ NextTask \/ Done

\* Independent balance from the inputs and the set of successful timer resumes.
Balance(t, i) ==
    5 + amount[1] + amount[2] +
    Cardinality({j \in Inbox : amount[j] >= 0 /\
        (firedAt[j] < t \/ (firedAt[j] = t /\ j < i))})

TurnVisibility == pc = "queried" =>
    /\ SavedState(1, 1) = 5 /\ SavedState(1, 2) = 5 + amount[1]
    /\ \A t \in 2..task, i \in Inbox : SavedState(t, i) = Balance(t, i)

OrderedReplies == pc = "queried" =>
    /\ Len(completions) = Cardinality({i \in Inbox : firedAt[i] <= task})
    /\ \A k \in DOMAIN completions :
        LET c == completions[k]
            i == c.index
            earlier == {j \in Inbox : firedAt[j] < firedAt[i] \/
                          (firedAt[j] = firedAt[i] /\ j < i)}
        IN /\ k = Cardinality(earlier) + 1 /\ c.visibleAt = firedAt[i]
           /\ c.value = IF amount[i] < 0 THEN "declined" ELSE Balance(firedAt[i], i+1)

CommittedProjection == pc = "queried" =>
    /\ query.view = Recorded
    /\ query.balance = Balance(task, 3)
=======================================================================
