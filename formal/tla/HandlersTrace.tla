------------------------- MODULE HandlersTrace -------------------------
EXTENDS Handlers

TallyScenario(name) ==
    request = CASE name = "Validator" ->
                       [adapter |-> "WorkflowRegistration", mode |-> "Inbox", name |-> "add", delta |-> -1]
                [] name = "WrongMode" ->
                       [adapter |-> "WorkflowRegistration", mode |-> "Projected", name |-> "later", delta |-> 4]
                [] name = "Unsupported" ->
                       [adapter |-> "MessageReplayRegistration", mode |-> "Concurrent", name |-> "unrecognized", delta |-> 4]
                [] name = "Resumed" ->
                       [adapter |-> "MessageReplayRegistration", mode |-> "Concurrent", name |-> "later", delta |-> 4]

Scenario(name) ==
    IF name \in {"Together", "Forward", "Reverse", "Canceled"}
    THEN /\ request.name = "reserve"
         /\ amount = IF name = "Together" THEN <<2,-1>> ELSE <<2,15>>
         /\ firedAt = CASE name = "Together" -> <<2,2>>
                        [] name = "Forward" -> <<2,3>>
                        [] OTHER -> <<3,2>>
    ELSE TallyScenario(name)

CounterObservation ==
    LET snapshots == [k \in DOMAIN writes |->
            <<writes[k].through, writes[k].turn, writes[k].value>>]
        replies == [k \in DOMAIN completions |->
            <<completions[k].index, completions[k].visibleAt, completions[k].value>>]
        owners == SelectSeq(<<"u1", "u2">>, LAMBDA id : (IF id = "u1" THEN 1 ELSE 2) \in timers)
    IN CASE pc = "queried" -> <<"count", task, query.balance>>
         [] pc \in {"recorded", "closed"} -> <<pc, task, snapshots, replies, owners>>
         [] turn = 2 -> <<"turn", task, snapshots, replies>>
         [] OTHER -> <<"inbox", task, accepted>>

Observe ==
    IF request.name = "reserve" THEN CounterObservation
    ELSE <<request.adapter, request.mode, request.name, request.delta,
           TallyBalance, accepted, Len(writes), Cardinality(timers), status>>

Finished(name) ==
    IF name = "Canceled" THEN pc = "closed"
    ELSE pc \in {"rejected", "settled"} \/ (pc = "queried" /\ task = LastTask)
========================================================================
