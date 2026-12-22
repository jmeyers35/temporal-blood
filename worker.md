# Run a concurrent worker

[The greeter](examples/pooldemo/main.blood) runs until it receives SIGINT or SIGTERM. With a local Temporal server on port 7233, run the worker in one terminal.

```sh
blood run --dev pooldemo.main -- 7233 greetings
```

Start a workflow in another terminal.

```sh
temporal workflow execute --task-queue greetings --type Greet --workflow-id "greet-$(uuidgen)" --input '"Ada"'
```

The result is `"Hello, Ada"`. Press Ctrl+C in the worker terminal. The worker prints `drained` after all slots exit.

Run `scripts/verify-worker 7233` to check concurrency and shutdown. The script starts two workflows on a new queue, sends SIGTERM during both activities, restarts the worker, and checks both results.

## Configure the worker

Pass a `temporal.ConnectionOptions` and a task queue to `temporal.WorkerOptions`. The worker uses the connection's identity, namespace, credentials, TLS policy, and RPC timeouts.

| Option | Default | Effect |
| --- | --- | --- |
| `workflows` | 2 slots, 2 pollers | Limits simultaneous workflow tasks and outstanding workflow polls. |
| `activities` | 4 slots, 2 pollers | Limits simultaneous activities and outstanding activity polls. |
| `poll_timeout_ms` | 60000 | Sets the RPC deadline for each long poll. |
| `max_task_queue_activities_per_second` | `.None` | Requests a server-side dispatch limit across the task queue. Use the same positive rate on all workers for that queue. |

Each slot owns a gRPC client. A slot reserves a poll permit before it asks for work and returns that permit before it starts the handler. No slot accepts a second task until it finishes the first. Set both counts to zero to disable a task type. Enable at least one type. For each enabled type, set `pollers` between 1 and `slots`.

## Register handlers and observe work

Provide `std.tasks.PoolTasks` and call `options.run<T, H, U>(stop, handler, activity, observe)`. The workflow handler `H` implements `temporal.WorkflowHandler<T>`. Use `run_with_messages<T, H, M, U>(stop, handler, messages, activity, observe)` to add a `temporal.MessageHandler` for queries and updates. The activity callback receives a mutable client and an activity. Return a `temporal.ActivityOutcome<U>` to complete, fail, cancel, or defer completion. Both result types implement `std.Json`.

The observer receives `Started` and `Stopped` once per validated run. Slots call the observer concurrently with `Polling`, `Empty`, `Received`, `Finished`, `TaskError`, and `Retrying` events. Keep the observer short. Use atomics or a channel for shared counters. A `Finished` event marks a task response or handoff for asynchronous completion. A workflow can require many tasks.

## Stop and recover

Create a fresh `std.tasks.CancelSource` for each run. Call `stop.cancel()` from another task or the observer to stop new polls. Already issued polls can still deliver work. The worker finishes accepted tasks and joins all slots before `run` returns. Close the source after the join. The worker does not interrupt active handlers or network calls. Allow time for the outstanding RPC deadlines and the handlers to finish.

A transient connection or poll failure causes that slot to reconnect. The retry delay starts at 100 ms and doubles up to 10 seconds. A successful task or empty poll resets it. A task error also delays the next poll. Temporal controls redelivery of failed tasks. A permanent poll failure stops the other slots, drains accepted work, and returns a `grpc.Status`.

The pool uses fixed limits and replays workflow history on each task. It has no sticky cache, adaptive tuner, or forced activity cancellation after a grace period.
