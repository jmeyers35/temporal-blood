------------------------- MODULE HandlersTrace -------------------------
EXTENDS Handlers

Scenario(name) ==
    request = CASE name = "Validator" ->
                       [adapter |-> "Stateful", mode |-> "Inbox", name |-> "add", delta |-> -1]
                [] name = "WrongMode" ->
                       [adapter |-> "Stateful", mode |-> "Projected", name |-> "later", delta |-> 4]
                [] name = "Unsupported" ->
                       [adapter |-> "Uncached", mode |-> "Concurrent", name |-> "unrecognized", delta |-> 4]
                [] name = "Resumed" ->
                       [adapter |-> "Uncached", mode |-> "Concurrent", name |-> "later", delta |-> 4]

Observe ==
    <<request.adapter, request.mode, request.name, request.delta,
      TallyBalance, accepted, Len(writes), Cardinality(timers), status>>

Finished == pc \in {"rejected", "settled"}
========================================================================
