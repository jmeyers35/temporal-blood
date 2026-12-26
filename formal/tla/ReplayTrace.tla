------------------------- MODULE ReplayTrace -------------------------
EXTENDS Replay

Scenario(name) == name = "Replay" /\ records = <<Timer(1)>> /\ innerId = "review" /\ closeAt = 2

Observe ==
    LET sent == IF pc = "send" THEN Len(commandGroups) + 1 ELSE 0
    IN <<cursor, groups, commandGroups, pending, sent>>

Finished(name) == pc = "send"
======================================================================
