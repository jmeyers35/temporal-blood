use std::time::Duration;
use temporalio_common_wasm::ActivityDefinition;
use temporalio_workflow::{
    ActivityOptions, SyncWorkflowContext, WorkflowContext, WorkflowContextView, WorkflowResult,
    workflow, workflow_methods,
};

struct Double;
impl ActivityDefinition for Double {
    type Input = i64;
    type Output = i64;
    fn name(&self) -> &str {
        if cfg!(feature = "different-activity") {
            "Triple"
        } else {
            "Double"
        }
    }
}

#[workflow]
#[derive(Default)]
pub struct WasmDouble {
    offset: i64,
    done: bool,
}

#[workflow_methods]
impl WasmDouble {
    #[signal]
    pub fn finish(&mut self, ctx: &mut SyncWorkflowContext<Self>, extra: i64) {
        assert_eq!(ctx.headers()["source"].data.as_slice(), br#""signal""#);
        self.offset += extra;
        self.done = true;
    }

    #[query]
    pub fn offset(&self, _ctx: &WorkflowContextView, _unused: i64) -> i64 {
        self.offset
    }

    #[update_validator(add)]
    fn validate_add(
        &self,
        _ctx: &WorkflowContextView,
        extra: &i64,
    ) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        if *extra <= 0 {
            return Err("expected positive offset".into());
        }
        Ok(())
    }

    #[update]
    pub async fn add(ctx: &mut WorkflowContext<Self>, extra: i64) -> i64 {
        assert_eq!(ctx.headers()["source"].data.as_slice(), br#""update""#);
        ctx.timer(Duration::from_millis(250)).await;
        ctx.state_mut(|s| s.offset += extra);
        ctx.state(|s| s.offset)
    }

    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, n: i64) -> WorkflowResult<i64> {
        assert_eq!(ctx.task_queue(), ctx.workflow_id());
        assert!(ctx.info().start_time().is_some());
        assert_eq!(ctx.info().execution_timeout(), Some(Duration::from_secs(45)));
        assert_eq!(ctx.headers()["source"].data.as_slice(), br#""wasm""#);
        assert!(ctx.patched("double-v2"));
        ctx.set_current_details("waiting for finish");
        let delta = ctx.random_stream("orders").random::<u32>() % 100;
        let value = ctx
            .execute_activity(
                Double,
                n + i64::from(delta),
                ActivityOptions::start_to_close_timeout(Duration::from_secs(10)),
            )
            .await?;
        assert_eq!(value, 2 * (n + i64::from(delta)));
        ctx.wait_condition(|s| s.done).await?;
        Ok(value - 2 * i64::from(delta)
            + ctx.state(|s| s.offset)
            + i64::from(cfg!(feature = "changed")))
    }
}

temporalio_workflow::export_workflow_module!([WasmDouble]);
