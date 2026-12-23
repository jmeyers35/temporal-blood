// Run from a checkout of temporalio/sdk-go with go test /path/to/reserve_test.go.
package handlers_test

import (
	"testing"
	"time"

	"go.temporal.io/sdk/temporal"
	"go.temporal.io/sdk/testsuite"
	"go.temporal.io/sdk/workflow"
)

func counter(ctx workflow.Context) (int, error) {
	value := 5
	if err := workflow.SetQueryHandler(ctx, "count", func() (int, error) {
		return value, nil
	}); err != nil {
		return 0, err
	}
	if err := workflow.SetUpdateHandler(ctx, "reserve", func(ctx workflow.Context, amount int) (int, error) {
		value += amount
		if amount == 10 {
			if err := workflow.Sleep(ctx, 4*time.Second); err != nil {
				return 0, err
			}
		}
		if err := workflow.Sleep(ctx, time.Second); err != nil {
			return 0, err
		}
		if amount < 0 {
			return 0, temporal.NewNonRetryableApplicationError("reservation declined", "BloodError", nil)
		}
		value++
		return value, nil
	}); err != nil {
		return 0, err
	}
	var delta int
	workflow.GetSignalChannel(ctx, "add").Receive(ctx, &delta)
	value += delta
	err := workflow.Await(ctx, func() bool { return workflow.AllHandlersFinished(ctx) })
	return value, err
}

func TestReservation(t *testing.T) {
	for _, decline := range []bool{false, true} {
		var suite testsuite.WorkflowTestSuite
		env := suite.NewTestWorkflowEnvironment()
		var accepted int
		var outcomes []int
		update := func(id string, amount int) {
			env.UpdateWorkflow("reserve", id, &testsuite.TestUpdateCallback{
				OnReject: func(err error) { t.Errorf("unexpected rejection %v", err) },
				OnAccept: func() { accepted++ },
				OnComplete: func(value any, err error) {
					if decline {
						if err == nil {
							t.Error("missing accepted failure")
						}
					} else if err != nil {
						t.Error(err)
					} else {
						outcomes = append(outcomes, value.(int))
					}
				},
			}, amount)
		}
		env.RegisterDelayedCallback(func() {
			if decline {
				update("A", -1)
			} else {
				update("A", 10)
			}
		}, 0)
		env.RegisterDelayedCallback(func() {
			q, err := env.QueryWorkflow("count")
			if err != nil {
				t.Fatal(err)
			}
			var value int
			if err := q.Get(&value); err != nil {
				t.Fatal(err)
			}
			if decline {
				if value != 4 {
					t.Errorf("pending %d", value)
				}
			} else {
				if value != 15 {
					t.Errorf("pending %d", value)
				}
				update("B", 15)
			}
		}, 100*time.Millisecond)
		env.RegisterDelayedCallback(func() {
			if decline {
				env.SignalWorkflow("add", 0)
			} else {
				env.SignalWorkflow("add", 2)
			}
		}, 200*time.Millisecond)
		env.ExecuteWorkflow(counter)
		var final int
		if err := env.GetWorkflowResult(&final); err != nil {
			t.Fatal(err)
		}
		t.Logf("accepted=%d outcomes=%v final=%d", accepted, outcomes, final)
		if decline {
			if accepted != 1 || final != 4 {
				t.Error("failed update lost its write")
			}
		} else if accepted != 2 || len(outcomes) != 2 || outcomes[0] != 33 || outcomes[1] != 34 || final != 34 {
			t.Error("incorrect settlement order")
		}
	}
}
