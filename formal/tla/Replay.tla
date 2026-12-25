---------------------------- MODULE Replay ----------------------------
EXTENDS Naturals, Sequences

CONSTANT Seconds
VARIABLES records, innerId, closeAt, cursor, groups, commandGroups, pending, pc
vars == <<records, innerId, closeAt, cursor, groups, commandGroups, pending, pc>>

Outer == [id |-> "review", label |-> "Outer"]
Inner == [id |-> innerId, label |-> "Inner"]
Timer(i) == [id |-> i, seconds |-> i]

\* apply_event(17) / remember, projected to numeric timer ID and whole seconds.
Init ==
    /\ records \in UNION {[1..n -> [id : 1..2, seconds : Seconds]] : n \in 0..2}
    /\ innerId \in {"review", "orders"}
    /\ closeAt \in {1, 2}
    /\ cursor = 0
    /\ groups = <<Outer>>
    /\ commandGroups = <<>>
    /\ pending = <<>>
    /\ pc = "enter"

EnterInner ==
    /\ pc = "enter"
    /\ groups' = IF groups[1].id = innerId THEN <<Inner>> ELSE Append(groups, Inner)
    /\ pc' = "timer"
    /\ UNCHANGED <<records, innerId, closeAt, cursor, commandGroups, pending>>

StartOperation ==
    LET i == cursor + 1
        fresh == i > Len(records)
        matches == fresh \/ (records[i].id = Timer(i).id /\ records[i].seconds = Timer(i).seconds)
    IN /\ pc = "timer"
       /\ cursor' = IF matches THEN i ELSE cursor
       /\ commandGroups' = IF fresh THEN Append(commandGroups, <<>>) ELSE commandGroups
       /\ pc' = IF ~matches THEN "mismatch"
                 ELSE IF i = closeAt THEN "continue" ELSE "leaveInner"
       /\ UNCHANGED <<records, innerId, closeAt, groups, pending>>

\* block attaches field 302 to command 10 before either defer runs.
ContinueAsNew ==
    /\ pc = "continue"
    /\ pending' = groups
    /\ pc' = IF closeAt = 1 THEN "leaveInner" ELSE "leaveOuter"
    /\ UNCHANGED <<records, innerId, closeAt, cursor, groups, commandGroups>>

\* Both scopes start at command index zero. The outer defer skips tagged slots.
LeaveGroup ==
    /\ pc \in {"leaveInner", "leaveOuter"}
    /\ commandGroups' = [i \in DOMAIN commandGroups |->
           IF commandGroups[i] = <<>> THEN groups ELSE commandGroups[i]]
    /\ groups' = IF pc = "leaveInner" THEN <<Outer>> ELSE <<>>
    /\ pc' = IF pc = "leaveOuter" THEN "decide"
              ELSE IF closeAt = 1 THEN "leaveOuter" ELSE "timer"
    /\ UNCHANGED <<records, innerId, closeAt, cursor, pending>>

DecideTask ==
    /\ pc = "decide"
    /\ pc' = IF cursor < Len(records) THEN "mismatch" ELSE "send"
    /\ UNCHANGED <<records, innerId, closeAt, cursor, groups, commandGroups, pending>>

Done == pc \in {"send", "mismatch"} /\ UNCHANGED vars
Next == EnterInner \/ StartOperation \/ ContinueAsNew \/ LeaveGroup \/ DecideTask \/ Done

Compatible == Len(records) <= closeAt /\ \A i \in DOMAIN records : records[i] = Timer(i)
ExactReplay ==
    /\ (pc = "mismatch" => ~Compatible)
    /\ (pc = "send" => Compatible /\ cursor = closeAt
                       /\ Len(commandGroups) + Len(records) = closeAt)

Expected(i) == IF i = 2 THEN <<Outer>>
               ELSE IF innerId = "review" THEN <<Inner>> ELSE <<Outer, Inner>>
ScopedTimers == pc = "send" =>
    \A i \in DOMAIN commandGroups : commandGroups[i] = Expected(Len(records) + i)
GroupedContinue == pc = "send" => pending = Expected(closeAt)
=======================================================================
