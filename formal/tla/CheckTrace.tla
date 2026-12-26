-------------------------- MODULE CheckTrace --------------------------
EXTENDS Observations

VARIABLE position

TraceInit ==
    /\ Init /\ Scenario(TraceName)
    /\ position = 1

InitialObservation == position = 1 => Observe = Trace[1]
CompleteTrace == (position = Len(Trace)) <=> Finished(TraceName)

TraceNext ==
    \/ /\ position < Len(Trace) /\ ~Finished(TraceName)
       /\ Next
       /\ position' = position + 1
       /\ Observe' # Observe /\ Observe' = Trace[position']
    \/ /\ position = Len(Trace) /\ Finished(TraceName)
       /\ UNCHANGED <<vars, position>>
=======================================================================
