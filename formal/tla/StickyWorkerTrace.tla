------------------------ MODULE StickyWorkerTrace ------------------------
EXTENDS StickyWorker

Scenario(name) == name = "StickyWorker" /\ run = <<"A", "A">> /\ entries[1].id = "A"

\* The task starts activation 6. The fetched history has a signal at 6.
Slot(s) ==
    LET n == Len(history[s])
        started == IF n = 0 THEN 0
                   ELSE IF history[s][n].source = "task" THEN 6 ELSE 3
    IN <<ticket[s], n, started>>

Observe ==
    LET cached == IF Len(entries) > 0 /\ entries[1].id = "A" THEN entries[1].last ELSE 0
    IN <<active["A"], cached, Slot(1), Slot(2)>>

Finished(name) == stage = <<"respond", "respond">> /\ ticket = <<1, 2>> /\ ~stop
==========================================================================
