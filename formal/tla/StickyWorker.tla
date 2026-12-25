-------------------------- MODULE StickyWorker --------------------------
EXTENDS Naturals, Sequences, FiniteSets

CONSTANT Capacity
Slots == 1..2
Runs == {"A", "B"}
VARIABLES run, stage, ticket, active, entries, history, reply, stop, joined, jobsClosed
vars == <<run, stage, ticket, active, entries, history, reply, stop, joined, jobsClosed>>

\* One warm entry. Slot 1 polls the normal queue, slot 2 the sticky queue.
\* Both polls have passed the cancellation check. One idle local worker.
Init ==
    /\ run \in {<<"A","A">>, <<"A","B">>}
    /\ stage = <<"poll","poll">>
    /\ ticket = <<0,0>>
    /\ active = [r \in Runs |-> 0]
    /\ \E r \in Runs : entries = <<[id |-> r, last |-> 3, writer |-> 0]>>
    /\ history = <<<<>>, <<>>>>
    /\ reply = <<"none","none">>
    /\ stop = FALSE /\ joined = 0 /\ jobsClosed = FALSE

\* Each checkout, save and release is a separate histories.with critical section.
Events(r, n) == [i \in 1..n |-> [run |-> r, id |-> i, source |-> "server"]]
Checkout(s) ==
    LET r == run[s]
        n == 1 + Cardinality({i \in Slots : ticket[i] # 0})
        hit == Len(entries) > 0 /\ entries[1].id = r
    IN /\ stage[s] = "poll"
       /\ ticket' = [ticket EXCEPT ![s] = n]
       /\ active' = [active EXCEPT ![r] = n]
       /\ entries' = IF hit THEN Tail(entries) ELSE entries
       /\ history' = [history EXCEPT ![s] =
            IF hit THEN Events(entries[1].id, entries[1].last) ELSE <<>>]
       /\ stage' = [stage EXCEPT ![s] = "claimed"]
       /\ UNCHANGED <<run, reply, stop, joined, jobsClosed>>

\* A speculative task and the loaded history can disagree at the same ID.
Cold(r) == [Events(r, 6) EXCEPT ![6].source = "task"]
Load(r) == Events(r, 7)
ResumeTask(s) ==
    LET r == run[s]
        delta == IF s = 1 THEN Cold(r) ELSE SubSeq(Cold(r), 4, 6)
        prefix == IF Head(delta).id = 1 THEN <<>>
                  ELSE IF Len(history[s]) = 3 THEN history[s]
                  ELSE SubSeq(Load(r), 1, Head(delta).id - 1)
        events == prefix \o delta
    IN /\ stage[s] = "claimed"
       /\ Len(events) = 6 /\ \A i \in DOMAIN events : events[i].id = i
       /\ history' = [history EXCEPT ![s] = events]
       /\ stage' = [stage EXCEPT ![s] = "respond"]
       /\ UNCHANGED <<run, ticket, active, entries, reply, stop, joined, jobsClosed>>

RespondWorkflow(s) ==
    /\ stage[s] = "respond"
    /\ \E result \in {"ok", "closed", "renewed", "reset", "failed"} :
        /\ reply' = [reply EXCEPT ![s] = result]
        /\ stage' = [stage EXCEPT ![s] = IF result = "ok" THEN "save" ELSE "release"]
    /\ UNCHANGED <<run, ticket, active, entries, history, stop, joined, jobsClosed>>

SaveHistory(s) ==
    LET r == run[s]
        owns == active[r] = ticket[s]
        kept == IF Len(entries) >= Capacity THEN Tail(entries) ELSE entries
        saved == [id |-> r, last |-> Len(history[s]), writer |-> ticket[s]]
    IN /\ stage[s] = "save"
       /\ entries' = IF owns THEN Append(kept, saved) ELSE entries
       /\ active' = IF owns THEN [active EXCEPT ![r] = 0] ELSE active
       /\ stage' = [stage EXCEPT ![s] = "release"]
       /\ UNCHANGED <<run, ticket, history, reply, stop, joined, jobsClosed>>

ReleaseCheckout(s) ==
    LET r == run[s]
    IN /\ stage[s] = "release"
       /\ active' = IF active[r] = ticket[s] THEN [active EXCEPT ![r] = 0] ELSE active
       /\ stage' = [stage EXCEPT ![s] = "finished"]
       /\ UNCHANGED <<run, ticket, entries, history, reply, stop, joined, jobsClosed>>

RequestShutdown ==
    /\ ~stop /\ stop' = TRUE
    /\ UNCHANGED <<run, stage, ticket, active, entries, history, reply, joined, jobsClosed>>

JoinSlot ==
    /\ stop /\ joined < 2 /\ stage[joined + 1] = "finished"
    /\ joined' = joined + 1
    /\ UNCHANGED <<run, stage, ticket, active, entries, history, reply, stop, jobsClosed>>

CloseJobs ==
    /\ joined = 2 /\ ~jobsClosed /\ jobsClosed' = TRUE
    /\ UNCHANGED <<run, stage, ticket, active, entries, history, reply, stop, joined>>

Done == jobsClosed /\ UNCHANGED vars
Next == (\E s \in Slots : Checkout(s) \/ ResumeTask(s) \/ RespondWorkflow(s)
                          \/ SaveHistory(s) \/ ReleaseCheckout(s))
        \/ RequestShutdown \/ JoinSlot \/ CloseJobs \/ Done

Rehydrated == \A s \in Slots : stage[s] \notin {"poll","claimed"} => history[s] = Cold(run[s])
BoundedCache == Len(entries) <= Capacity
PublishedSafely ==
    \A k \in DOMAIN entries :
        LET e == entries[k]
        IN /\ \A s \in Slots : run[s] = e.id => ticket[s] <= e.writer
           /\ e.writer # 0 => \E s \in Slots : run[s] = e.id /\ ticket[s] = e.writer
                                              /\ reply[s] = "ok" /\ e.last = 6
LatestSaved ==
    \A s \in Slots :
        (run[1] = run[2] /\ stage[s] = "release" /\ reply[s] = "ok" /\
         (\A i \in Slots : ticket[i] <= ticket[s])) =>
            (Len(entries) = 1 /\ entries[1].writer = ticket[s])
Drained == jobsClosed =>
    /\ stop /\ joined = 2
    /\ \A s \in Slots : stage[s] = "finished" /\ active[run[s]] = 0
========================================================================
