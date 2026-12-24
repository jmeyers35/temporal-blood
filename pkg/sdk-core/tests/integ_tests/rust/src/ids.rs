use temporalio_macros::{workflow, workflow_methods};
use temporalio_sdk::{SyncWorkflowContext, WorkflowContext, WorkflowResult};

// Compare the invariant, not the random bytes. The SDKs have different PRNGs.
#[workflow]
#[derive(Default)]
pub struct Ids {
    values: Vec<String>,
    done: bool,
    issued: i64,
}

#[workflow_methods]
impl Ids {
    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, _input: i64) -> WorkflowResult<i64> {
        let first = ctx.uuid4();
        ctx.wait_condition(|s| s.done).await?;
        let mut values = ctx.state(|s| s.values.clone());
        values.extend([first, ctx.uuid4()]);
        values.sort();
        values.dedup();
        Ok(values.len() as i64 + ctx.state(|s| s.issued))
    }

    #[signal]
    pub async fn draw(ctx: &mut WorkflowContext<Self>, count: i64) {
        for _ in 0..count {
            let _ = ctx.uuid4();
        }
        let id = ctx.uuid4();
        ctx.state_mut(|s| s.values.push(id));
    }

    #[update]
    pub async fn issue(ctx: &mut WorkflowContext<Self>, count: i64) -> bool {
        for _ in 0..count {
            let _ = ctx.uuid4();
        }
        let id = ctx.uuid4();
        let fresh = ctx.state(|s| !s.values.contains(&id));
        if fresh {
            ctx.state_mut(|s| s.issued += 1);
        }
        fresh
    }

    #[signal]
    pub fn finish(&mut self, _ctx: &mut SyncWorkflowContext<Self>, _input: i64) {
        self.done = true;
    }
}
