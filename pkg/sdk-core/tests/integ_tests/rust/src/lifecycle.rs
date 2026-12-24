use std::time::Duration;
use temporalio_common::{RetryPolicy, error::ApplicationFailure};
use temporalio_macros::{activities, workflow, workflow_methods};
use temporalio_sdk::{
    ActivityOptions, CancellableFuture, WorkflowContext, WorkflowResult, WorkflowTermination,
    activities::{ActivityContext, ActivityError},
};
use temporalio_workflow::ActivityCancellationType;

pub struct Inventory;

fn out_of_stock() -> ApplicationFailure {
    ApplicationFailure::builder("out of stock")
        .type_name("BloodError".to_string())
        .non_retryable(true)
        .build()
}

#[activities]
impl Inventory {
    #[activity(name = "Validate")]
    pub async fn validate(_ctx: ActivityContext, item: String) -> Result<String, ActivityError> {
        if matches!(item.as_str(), "fast" | "slow") {
            tokio::time::sleep(Duration::from_millis(if item == "fast" {
                1600
            } else {
                1900
            }))
            .await;
        }
        if item == "empty" {
            return Err(out_of_stock().into());
        }
        Ok(item)
    }

    #[activity(name = "Transfer")]
    pub async fn transfer(ctx: ActivityContext, scenario: String) -> Result<String, ActivityError> {
        if ctx.info().attempt == 1 {
            if scenario == "heartbeat" || scenario == "heartbeat-retry" {
                ctx.record_heartbeat("page-7".to_string()).await?;
                if scenario == "heartbeat-retry" {
                    return Err(ApplicationFailure::builder("try again")
                        .type_name("Transient".to_string())
                        .build()
                        .into());
                }
            }
            // Keep the attempt running until the driver kills this worker or cancels it.
            loop {
                tokio::select! {
                    _ = ctx.cancelled() => return Err(ActivityError::cancelled()),
                    _ = tokio::time::sleep(Duration::from_millis(300)) => {
                        if scenario == "activity-cancel" {
                            ctx.record_heartbeat(()).await?;
                        }
                    }
                }
            }
        }
        let saved = ctx
            .heartbeat_details()
            .deserialize::<String>()?
            .expect("missing checkpoint");
        Ok(format!("resumed {saved}"))
    }
}

#[workflow]
#[derive(Default)]
pub struct Lifecycle {
    stamped: String,
}

#[workflow_methods]
impl Lifecycle {
    #[signal]
    pub fn stamp(&mut self, _ctx: &mut temporalio_sdk::SyncWorkflowContext<Self>, value: String) {
        self.stamped = value;
    }

    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, scenario: String) -> WorkflowResult<String> {
        match scenario.as_str() {
            endpoint if endpoint.starts_with("nexus-") => order(ctx, endpoint).await,
            "continue" => match ctx.continue_as_new("resumed".into(), Default::default())? {},
            "resumed" => Ok(scenario),
            "patch" => Ok(if ctx.patched("price-v2") { "v2" } else { "v1" }.into()),
            "reject" => Err(out_of_stock().into()),
            "blocked" => {
                ctx.timer(Duration::from_secs(60)).await;
                Ok("expired".into())
            }
            "cancel" => {
                ctx.cancelled().await;
                Err(WorkflowTermination::cancelled())
            }
            "intercept" => {
                ctx.wait_condition(|s| !s.stamped.is_empty()).await?;
                ctx.timer(Duration::from_secs(1)).await;
                Ok(ctx.state(|s| s.stamped.clone()))
            }
            "groups" => {
                use temporalio_workflow::EventGroup;
                let tick = Duration::from_secs(1);
                ctx.timer(tick).await;
                let review = ctx.with_event_group(EventGroup::new("review").with_label("Review"));
                review.timer(tick).await;
                let nested = review.with_event_group(EventGroup::new("check"));
                let item = nested
                    .execute_activity(
                        Inventory::validate,
                        "tea".to_string(),
                        ActivityOptions::start_to_close_timeout(Duration::from_secs(10)),
                    )
                    .await?;
                review.timer(tick).await;
                ctx.timer(tick).await;
                Ok(item)
            }
            "parallel" => {
                let validate = |item: &str| {
                    ctx.execute_local_activity(
                        Inventory::validate,
                        item.to_string(),
                        Default::default(),
                    )
                };
                let (a, b) = futures::join!(validate("fast"), validate("slow"));
                Ok(format!("{}/{}", a?, b?))
            }
            "codec" | "propagate" => {
                let item = if scenario == "codec" {
                    "packed"
                } else {
                    "empty"
                };
                Ok(ctx
                    .execute_activity(
                        Inventory::validate,
                        item.to_string(),
                        ActivityOptions::start_to_close_timeout(Duration::from_secs(10)),
                    )
                    .await?)
            }
            "failure" => Ok(ctx
                .execute_activity(
                    Inventory::validate,
                    "empty".to_string(),
                    ActivityOptions::start_to_close_timeout(Duration::from_secs(10)),
                )
                .await
                .unwrap_or_else(|_| "rejected".into())),
            "heartbeat" | "heartbeat-retry" | "deadline" | "activity-cancel" => {
                let timeout = if scenario == "deadline" { 1 } else { 10 };
                let options =
                    ActivityOptions::with_start_to_close_timeout(Duration::from_secs(timeout))
                        .heartbeat_timeout(Duration::from_secs(2))
                        .cancellation_type(ActivityCancellationType::WaitCancellationCompleted)
                        .retry_policy(
                            RetryPolicy::builder()
                                .maximum_attempts(if scenario.starts_with("heartbeat") {
                                    2
                                } else {
                                    1
                                })
                                .build(),
                        )
                        .build();
                let transfer = ctx.execute_activity(Inventory::transfer, scenario.clone(), options);
                if scenario == "activity-cancel" {
                    ctx.timer(Duration::from_secs(2)).await;
                    transfer.cancel();
                }
                Ok(transfer.await.unwrap_or_else(|_| "stopped".into()))
            }
            _ => panic!("unrecognized scenario"),
        }
    }
}

async fn order(ctx: &WorkflowContext<Lifecycle>, endpoint: &str) -> WorkflowResult<String> {
    use temporalio_common::protos::coresdk::{
        AsJsonPayloadExt, FromJsonPayloadExt, nexus::nexus_operation_result::Status,
    };
    use temporalio_workflow::NexusOperationOptions;

    let start = |operation: &str, input: &str| {
        ctx.start_nexus_operation(
            NexusOperationOptions::builder()
                .endpoint(endpoint)
                .service("Shop")
                .operation(operation)
                .input(input.as_json_payload().unwrap())
                .schedule_to_close_timeout(Duration::from_secs(30))
                .nexus_header([("shop-zone".to_string(), "east".to_string())].into())
                .build(),
        )
    };
    let completed = |result| match result {
        Some(Status::Completed(payload)) => String::from_json_payload(&payload).unwrap(),
        other => panic!("expected success, got {other:?}"),
    };
    let selected = completed(start("Select", "tea").await?.result().await.status);
    let discount = start("Discount", &selected).await.unwrap_err();
    assert!(discount.operation_failure().is_some());
    let receipt = completed(start("Prepare", &selected).await?.result().await.status);
    let hold = start("Hold", &receipt).await?;
    assert!(hold.operation_token.is_some());
    hold.cancel();
    assert!(matches!(
        hold.result().await.status,
        Some(Status::Cancelled(_))
    ));
    Ok(format!("{receipt}, hold canceled"))
}
