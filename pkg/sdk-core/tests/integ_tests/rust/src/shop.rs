use std::time::Duration;
use temporalio_macros::{activities, workflow, workflow_methods};
use temporalio_sdk::{
    ActivityOptions, CancellableFuture, ChildWorkflowOptions, WorkflowContext, WorkflowResult,
    activities::{ActivityContext, ActivityError},
};

pub struct Catalog;

#[activities]
impl Catalog {
    #[activity(name = "LookupPrice")]
    pub async fn lookup(_ctx: ActivityContext, item: String) -> Result<String, ActivityError> {
        assert_eq!(item, "tea");
        Ok("10".into())
    }
}

#[workflow]
#[derive(Default)]
pub struct Quote;

#[workflow_methods]
impl Quote {
    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, item: String) -> WorkflowResult<String> {
        let price = ctx
            .execute_activity(
                Catalog::lookup,
                item.clone(),
                ActivityOptions::start_to_close_timeout(Duration::from_secs(15)),
            )
            .await?;
        ctx.timer(Duration::from_secs(1)).await;
        Ok(format!("{item} costs {price}"))
    }
}

#[workflow]
#[derive(Default)]
pub struct Review;

#[workflow_methods]
impl Review {
    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, item: String) -> WorkflowResult<String> {
        ctx.timer(Duration::from_secs(if item == "manual" { 30 } else { 1 }))
            .await;
        Ok(format!("approved {item}"))
    }
}

#[workflow]
#[derive(Default)]
pub struct Checkout;

#[workflow_methods]
impl Checkout {
    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, item: String) -> WorkflowResult<String> {
        let id = format!("{}-review", ctx.workflow_id());
        let child =
            ctx.start_child_workflow(Review::run, item, ChildWorkflowOptions::workflow_id(id));
        let mut deadline = Box::pin(ctx.timer(Duration::from_secs(3)));
        let mut result = Box::pin(child.await?.result());
        temporalio_sdk::workflows::select! {
            approved = &mut result => {
                deadline.cancel();
                Ok(approved?)
            }
            _ = &mut deadline => { result.cancel(); Ok("expired".into()) },
        }
    }
}

#[workflow]
#[derive(Default)]
pub struct LocalPrice;

#[workflow_methods]
impl LocalPrice {
    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, item: String) -> WorkflowResult<String> {
        Ok(ctx
            .execute_local_activity(Catalog::lookup, item, Default::default())
            .await?)
    }
}
