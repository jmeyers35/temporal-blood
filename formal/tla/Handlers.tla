--------------------------- MODULE Handlers ---------------------------
EXTENDS Integers, Sequences, FiniteSets

CONSTANT Amounts
VARIABLES request, accepted, status, amount, firedAt, task, turn, writes,
          timers, completions, query, pc
inputs == <<request, amount, firedAt>>
vars == <<inputs, accepted, status, task, turn, writes, timers, completions, query, pc>>
Inbox == 1..2
LastTask == IF 3 \in {firedAt[i] : i \in Inbox} THEN 3 ELSE 2

\* TallyDefinition uses the same admission rules in both adapters and all StateModes.
Tally == [adapter : {"WorkflowRegistration", "MessageReplayRegistration"}, mode : {"Inbox", "Projected", "Concurrent"},
          name : {"add", "later", "unrecognized"}, delta : {-1,4}]

Init ==
    /\ \/ /\ request = [adapter |-> "WorkflowRegistration", mode |-> "Concurrent", name |-> "reserve", delta |-> 0]
          /\ amount \in [Inbox -> (Amounts \cup {-1})]
          /\ firedAt \in {<<2,2>>, <<2,3>>, <<3,2>>}
       \/ /\ request \in {r \in Tally : r.name = "add" \/ r.delta = 4}
          /\ amount = <<>> /\ firedAt = <<>>
    /\ accepted = 0 /\ status = "none" /\ pc = "admit"
    /\ task = 1 /\ turn = 1
    /\ writes = <<>> /\ timers = {} /\ completions = <<>>
    /\ query = [view |-> <<>>, balance |-> 5]

\* route(validate=true), then admit_answer, before handle_updates appends to inbox.
DefinitionDeferred == request.name \in {"later", "reserve"}
RegistryDeferred == request.mode = "Concurrent" /\ DefinitionDeferred
MissingHandler == IF request.name = "later" THEN "no deferred handler for later"
                  ELSE "no deferred handler for unrecognized"
Admit ==
    LET invalid == request.name = "add" /\ request.delta < 0
        deferred == request.name # "add"
        reject == invalid \/ (deferred /\ ~RegistryDeferred)
    IN /\ pc = "admit"
       /\ accepted' = IF reject THEN accepted ELSE accepted + 1
       /\ status' = IF invalid THEN "negative"
                    ELSE IF reject THEN MissingHandler
                    ELSE "accepted"
       /\ pc' = IF reject THEN "rejected"
                ELSE IF request.name = "reserve" THEN IF accepted = 0 THEN "admit" ELSE "dispatch"
                ELSE IF deferred THEN "resume" ELSE "sync"
       /\ UNCHANGED <<inputs, task, turn, writes, timers, completions, query>>

\* TallyDefinition.resume returns twice the input. Both adapters restore via timeline.
ResumeTally ==
    /\ pc = "resume" /\ RegistryDeferred
    /\ completions' = <<[index |-> 1, visibleAt |-> task, value |-> 2 * request.delta]>>
    /\ status' = "completed" /\ pc' = "settled"
    /\ UNCHANGED <<inputs, accepted, task, turn, writes, timers, query>>

\* BaseWorkflowContext.saved_state after run_handler has cleared the previous local copy.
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
                   value |-> IF success THEN value ELSE "reservation declined"]
    IN /\ pc = "dispatch"
       /\ timers' = IF task = 1 THEN timers \cup {turn} ELSE IF resume THEN timers \ {turn} ELSE timers
       /\ writes' = IF task = 1 \/ (resume /\ success)
                     THEN Append(writes, snapshot) ELSE writes
       /\ completions' = IF resume THEN Append(completions, result) ELSE completions
       /\ turn' = turn + 1
       /\ pc' = IF turn = 2 THEN "recorded" ELSE "dispatch"
       /\ UNCHANGED <<inputs, accepted, status, task, query>>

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
    /\ UNCHANGED <<inputs, accepted, status, timers, task, turn, writes, completions>>

NextTask ==
    /\ pc = "queried" /\ task < LastTask
    /\ task' = task + 1 /\ turn' = 1 /\ pc' = "dispatch"
    /\ UNCHANGED <<inputs, accepted, status, timers, writes, completions, query>>

\* Event 20 instead of the last firing. Registered.run cancels only unfinished updates.
CancelPending ==
    /\ pc = "queried" /\ task = 2 /\ LastTask = 3
    /\ LET i == CHOOSE j \in Inbox : \A c \in DOMAIN completions : completions[c].index # j
       IN /\ timers' = timers \ {i}
          /\ completions' = Append(completions, [index |-> i, visibleAt |-> task + 1, value |-> "handler canceled"])
    /\ task' = task + 1 /\ pc' = "closed"
    /\ UNCHANGED <<inputs, accepted, status, turn, writes, query>>

Done ==
    /\ (pc \in {"rejected", "sync", "settled", "closed"} \/ (pc = "queried" /\ task = LastTask))
    /\ UNCHANGED vars
Next == Admit \/ ResumeTally \/ RunHandler \/ Project \/ NextTask \/ CancelPending \/ Done

TallyBalance ==
    IF accepted = 0 THEN 5
    ELSE IF request.name = "add" THEN 5 + request.delta
    ELSE IF completions = <<>> THEN 5 ELSE 5 + completions[1].value

NoEffects ==
    /\ pc = "rejected" /\ accepted = 0
    /\ writes = <<>> /\ timers = {} /\ completions = <<>>

ValidatorRejection ==
    (request.name = "add" /\ request.delta < 0 /\ pc # "admit") =>
        (NoEffects /\ status = "negative")

SyncAdmission ==
    (request.name = "add" /\ request.delta >= 0 /\ pc # "admit") =>
        /\ pc = "sync" /\ accepted = 1 /\ status = "accepted"
        /\ TallyBalance = 5 + request.delta

DeferredAdmission ==
    (request.name # "add" /\ (pc # "admit" \/ status # "none")) =>
        CASE request.name = "reserve" ->
                 status = "accepted" /\ accepted = (IF pc = "admit" THEN 1 ELSE 2)
          [] request.name = "unrecognized" ->
                 NoEffects /\ status = "no deferred handler for unrecognized"
          [] request.name = "later" /\ request.mode # "Concurrent" ->
                 NoEffects /\ status = "no deferred handler for later"
          [] OTHER ->
                 accepted = 1 /\ pc \in {"resume", "settled"} /\
                 (pc = "resume" => status = "accepted" /\ completions = <<>> /\ TallyBalance = 5)

TallyResume == pc = "settled" =>
    /\ request.name = "later" /\ status = "completed"
    /\ completions = <<[index |-> 1, visibleAt |-> 1, value |-> request.delta + request.delta]>>
    /\ TallyBalance = 13

\* Independent balance from the inputs and the set of successful timer resumes.
Balance(t, i) ==
    5 + amount[1] + amount[2] +
    Cardinality({j \in Inbox : amount[j] >= 0 /\
        (firedAt[j] < t \/ (firedAt[j] = t /\ j < i))})

TurnVisibility == pc = "queried" =>
    /\ SavedState(1, 1) = 5 /\ SavedState(1, 2) = 5 + amount[1]
    /\ \A t \in 2..task, i \in Inbox : SavedState(t, i) = Balance(t, i)

ReplyMatches(k) ==
    LET c == completions[k]
        i == c.index
        earlier == {j \in Inbox : firedAt[j] < firedAt[i] \/
                      (firedAt[j] = firedAt[i] /\ j < i)}
    IN /\ k = Cardinality(earlier) + 1 /\ c.visibleAt = firedAt[i]
       /\ c.value = IF amount[i] < 0 THEN "reservation declined" ELSE Balance(firedAt[i], i+1)

OrderedReplies == pc \in {"recorded", "queried"} =>
    /\ Len(completions) = Cardinality({i \in Inbox : firedAt[i] <= task})
    /\ \A k \in DOMAIN completions : ReplyMatches(k)

PendingTimers == (request.name = "reserve" /\ pc # "closed") =>
    timers = {i \in Inbox :
        LET through == IF i < turn THEN task ELSE task - 1
        IN through >= 1 /\ through < firedAt[i]}

PendingCancellation == pc = "closed" =>
    /\ task = 3 /\ timers = {} /\ Len(completions) = 2
    /\ ReplyMatches(1)
    /\ completions[2] = [index |-> CHOOSE i \in Inbox : firedAt[i] = 3,
                         visibleAt |-> 3, value |-> "handler canceled"]
    /\ SavedState(3, 3) = Balance(2, 3)

CommittedProjection == pc = "queried" =>
    /\ query.view = Recorded
    /\ query.balance = Balance(task, 3)
=======================================================================
