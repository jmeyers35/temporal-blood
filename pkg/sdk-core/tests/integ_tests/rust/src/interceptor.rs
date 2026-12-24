use temporalio_sdk::workflow_interceptors::{
    CancellableWorkflowOutboundFuture, HandleSignalInput, HandleSignalResult, StartTimerInput,
    WorkflowInterceptor, WorkflowInterceptorConstructor, WorkflowInterceptorContext,
    WorkflowInterceptorFuture, WorkflowNext,
};
use temporalio_workflow::TimerResult;

struct Stamp(char);

pub fn stamp(letter: char) -> WorkflowInterceptorConstructor {
    WorkflowInterceptorConstructor::new(move |_| Stamp(letter))
}

impl WorkflowInterceptor for Stamp {
    fn handle_signal<'a>(
        &'a self,
        _ctx: WorkflowInterceptorContext,
        mut input: HandleSignalInput,
        next: WorkflowNext<
            'a,
            HandleSignalInput,
            WorkflowInterceptorFuture<'a, HandleSignalResult>,
        >,
    ) -> WorkflowInterceptorFuture<'a, HandleSignalResult> {
        if input.name() == "stamp" {
            input.input_mut::<String>().unwrap().push(self.0);
        }
        next.run(input)
    }

    fn start_timer(
        &self,
        ctx: WorkflowInterceptorContext,
        mut input: StartTimerInput,
        next: WorkflowNext<
            'static,
            StartTimerInput,
            CancellableWorkflowOutboundFuture<TimerResult>,
        >,
    ) -> CancellableWorkflowOutboundFuture<TimerResult> {
        if ctx.task_queue().starts_with("parity-intercept-") {
            input
                .options_mut()
                .summary
                .get_or_insert_default()
                .push(self.0);
        }
        next.run(input)
    }
}
