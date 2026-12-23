use serde::{Deserialize, Serialize};
use std::time::Duration;
use temporalio_common::{RetryPolicy, error::ApplicationFailure};
use temporalio_macros::{activities, workflow, workflow_methods};
use temporalio_sdk::{
    ActivityOptions, CancellableFuture, SyncWorkflowContext, WorkflowContext, WorkflowContextView,
    WorkflowResult,
    activities::{ActivityContext, ActivityError},
};
use temporalio_workflow::ActivityCloseTimeouts;

pub struct Reminders;

#[activities]
impl Reminders {
    #[activity(name = "Remind")]
    pub async fn remind(ctx: ActivityContext, item: String) -> Result<String, ActivityError> {
        let attempt = ctx.info().attempt;
        if item == "urgent" && attempt == 1 {
            return Err(ApplicationFailure::builder("mailbox busy")
                .type_name("Unavailable".to_string())
                .build()
                .into());
        }
        if item == "slow" {
            tokio::time::sleep(Duration::from_secs(2)).await;
        }
        Ok(format!("review {item} on attempt {attempt}"))
    }
}

#[derive(Clone, Default, Deserialize, Serialize)]
pub struct Status {
    item: String,
    reviewer: String,
    withdrawn: bool,
    reminded: bool,
}

#[workflow]
#[derive(Default)]
pub struct Approval {
    status: Status,
}

impl Approval {
    fn decided(&self) -> bool {
        self.status.withdrawn || !self.status.reviewer.is_empty()
    }
}

#[workflow_methods]
impl Approval {
    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, item: String) -> WorkflowResult<Status> {
        let seconds = if matches!(item.as_str(), "urgent" | "slow") {
            3
        } else {
            30
        };
        ctx.state_mut(|s| s.status.item = item.clone());
        // The Rust SDK polls select branches in order. A decision visible
        // in the same activation as expiry takes precedence.
        let mut deadline = Box::pin(ctx.timer(Duration::from_secs(seconds)));
        let mut decision = Box::pin(ctx.wait_condition(Self::decided));
        temporalio_sdk::workflows::select! {
            ready = &mut decision => {
                ready?;
                deadline.cancel();
            }
            _ = &mut deadline => {
                let options = ActivityOptions::with_close_timeouts(
                    ActivityCloseTimeouts::ScheduleAndStartToClose {
                        start_to_close: Duration::from_secs(5),
                        schedule_to_close: Duration::from_secs(30),
                    },
                )
                    .retry_policy(RetryPolicy::builder()
                        .initial_interval(Duration::from_millis(500))
                        .maximum_attempts(4)
                        .build())
                    .build();
                ctx.execute_activity(Reminders::remind, item, options).await?;
                ctx.state_mut(|s| s.status.reminded = true);
                decision.await?;
            }
        }
        Ok(ctx.state(|s| s.status.clone()))
    }

    #[query]
    pub fn status(&self, _ctx: &WorkflowContextView) -> Status {
        self.status.clone()
    }

    #[signal]
    pub fn withdraw(&mut self, _ctx: &mut SyncWorkflowContext<Self>) {
        self.status.withdrawn = true;
    }

    #[update_validator(approve)]
    fn validate(
        &self,
        _ctx: &WorkflowContextView,
        name: &String,
    ) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        if name.is_empty() || self.decided() {
            return Err("invalid approval".into());
        }
        Ok(())
    }

    #[update]
    pub fn approve(&mut self, _ctx: &mut SyncWorkflowContext<Self>, name: String) -> String {
        self.status.reviewer = name.clone();
        name
    }
}
