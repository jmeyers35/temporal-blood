use std::time::Duration;
use temporalio_client::{
    Client, ClientOptions, Connection, ConnectionOptions, Url, WorkflowGetResultOptions,
    WorkflowStartOptions,
};
use temporalio_common::{
    data_converters::{
        DataConverter, DefaultFailureConverter, DefaultPayloadCodec, FailureConverter,
        PayloadConversionError, PayloadConverter, SerializationContextData,
    },
    error::{ApplicationFailure, IncomingError, OutgoingError},
    protos::{
        coresdk::AsJsonPayloadExt,
        temporal::api::{
            common::v1::{ActivityType, Payloads, WorkflowExecution, WorkflowType},
            enums::v1::{
                ApplicationErrorCategory, NexusHandlerErrorRetryBehavior, RetryState, TimeoutType,
            },
            failure::v1::{failure::FailureInfo as Info, *},
            history::v1::History,
        },
    },
};
use temporalio_macros::{activities, workflow, workflow_methods};
use temporalio_sdk::{
    ActivityOptions, Runtime, Worker, WorkerOptions, WorkflowContext, WorkflowResult,
    activities::{ActivityContext, ActivityError},
    workflow_replayer::{
        WorkflowReplayError, WorkflowReplayFailure, WorkflowReplayer, WorkflowReplayerOptions,
    },
};

fn details(value: &str) -> Option<Payloads> {
    Some(Payloads {
        payloads: vec![value.as_json_payload().unwrap()],
    })
}

fn inventory_failure() -> Failure {
    let causes = [
        (
            "declined",
            Info::ApplicationFailureInfo(ApplicationFailureInfo {
                r#type: "Inventory".into(),
                non_retryable: true,
                details: details("empty"),
                next_retry_delay: Some(Duration::from_millis(1250).try_into().unwrap()),
                category: ApplicationErrorCategory::Benign as i32,
            }),
        ),
        (
            "child",
            Info::ChildWorkflowExecutionFailureInfo(ChildWorkflowExecutionFailureInfo {
                namespace: "warehouse".into(),
                workflow_execution: Some(WorkflowExecution {
                    workflow_id: "check".into(),
                    run_id: "run".into(),
                }),
                workflow_type: Some(WorkflowType {
                    name: "Stock".into(),
                }),
                initiated_event_id: 17,
                started_event_id: 19,
                retry_state: RetryState::MaximumAttemptsReached as i32,
            }),
        ),
        (
            "activity",
            Info::ActivityFailureInfo(ActivityFailureInfo {
                scheduled_event_id: 7,
                started_event_id: 9,
                identity: "picker".into(),
                activity_type: Some(ActivityType {
                    name: "Pick".into(),
                }),
                activity_id: "pick-1".into(),
                retry_state: RetryState::Timeout as i32,
            }),
        ),
        (
            "operation",
            Info::NexusOperationExecutionFailureInfo(NexusOperationFailureInfo {
                scheduled_event_id: 4,
                endpoint: "east".into(),
                service: "Shop".into(),
                operation: "Reserve".into(),
                operation_token: "token".into(),
                ..Default::default()
            }),
        ),
        (
            "handler",
            Info::NexusHandlerFailureInfo(NexusHandlerFailureInfo {
                r#type: "UNAVAILABLE".into(),
                retry_behavior: NexusHandlerErrorRetryBehavior::Retryable as i32,
            }),
        ),
        (
            "timeout",
            Info::TimeoutFailureInfo(TimeoutFailureInfo {
                timeout_type: TimeoutType::Heartbeat as i32,
                last_heartbeat_details: details("page"),
            }),
        ),
        (
            "canceled",
            Info::CanceledFailureInfo(CanceledFailureInfo {
                identity: "buyer".into(),
                details: details("stop"),
            }),
        ),
    ];
    *causes
        .into_iter()
        .rev()
        .fold(None, |cause, (message, info)| {
            Some(Box::new(Failure {
                message: message.into(),
                cause,
                failure_info: Some(info),
                ..Default::default()
            }))
        })
        .unwrap()
}

struct InventoryConverter;

impl FailureConverter for InventoryConverter {
    fn to_failure(
        &self,
        err: OutgoingError,
        payloads: &PayloadConverter,
        ctx: &SerializationContextData,
    ) -> Failure {
        if matches!(err, OutgoingError::Activity(_)) {
            return inventory_failure();
        }
        DefaultFailureConverter::default().to_failure(err, payloads, ctx)
    }

    fn to_error(
        &self,
        failure: Failure,
        payloads: &PayloadConverter,
        ctx: &SerializationContextData,
    ) -> Result<IncomingError, PayloadConversionError> {
        DefaultFailureConverter::default().to_error(failure, payloads, ctx)
    }
}

pub struct Inventory;

#[activities]
impl Inventory {
    #[activity(name = "Echo")]
    pub async fn echo(_ctx: ActivityContext, _item: String) -> Result<String, ActivityError> {
        Err(ApplicationFailure::builder("declined")
            .non_retryable(true)
            .build()
            .into())
    }
}

#[workflow]
#[derive(Default)]
pub struct Echo;

#[workflow_methods]
impl Echo {
    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, item: String) -> WorkflowResult<String> {
        let error = ctx
            .execute_activity(
                Inventory::echo,
                item,
                ActivityOptions::start_to_close_timeout(Duration::from_secs(10)),
            )
            .await
            .unwrap_err();
        // A changed chain must alter the command sequence even on replayers that ignore result bytes.
        if error.cause().map(IncomingError::failure) != Some(&inventory_failure()) {
            ctx.timer(Duration::from_secs(1)).await;
            return Ok("wrong cause".into());
        }
        Ok("declined".into())
    }
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().collect();
    let runtime = Runtime::from_current_tokio(Default::default())?;
    let url = Url::parse(&format!("http://127.0.0.1:{}", args[1]))?;
    let conn = Connection::connect(ConnectionOptions::new(url).build()).await?;
    let converter = DataConverter::new(Default::default(), InventoryConverter, DefaultPayloadCodec);
    let client = Client::new(
        conn,
        ClientOptions::new("default")
            .data_converter(converter.clone())
            .build(),
    )?;
    let queue = args[2].clone();
    if args[3] == "write" {
        let options = WorkerOptions::new(queue.clone())
            .register_workflow::<Echo>()?
            .register_activities(Inventory)
            .build();
        let mut worker = Worker::new(&runtime, client.clone(), options)?;
        let stop = worker.shutdown_handle();
        let handle = client
            .start_workflow(
                Echo::run,
                "tea".into(),
                WorkflowStartOptions::new(queue.clone(), queue).build(),
            )
            .await?;
        let result = async {
            let result = tokio::time::timeout(
                Duration::from_secs(30),
                handle.get_result(WorkflowGetResultOptions::default()),
            )
            .await;
            stop();
            result
        };
        let (run, output) = tokio::join!(worker.run(), result);
        run?;
        assert_eq!(output??, "declined");
    } else {
        let handle = client.get_workflow_handle::<temporalio_client::UntypedWorkflow>(&queue);
        let mut events = handle
            .fetch_history(Default::default())
            .into_events()
            .await?;
        if args[3] == "corrupt" {
            use temporalio_common::protos::temporal::api::history::v1::history_event::Attributes;
            for event in &mut events {
                if let Some(Attributes::ActivityTaskFailedEventAttributes(attrs)) =
                    &mut event.attributes
                {
                    let Some(Info::ApplicationFailureInfo(app)) =
                        &mut attrs.failure.as_mut().unwrap().failure_info
                    else {
                        panic!()
                    };
                    app.category = 0;
                }
            }
        }
        let options = WorkflowReplayerOptions::new()
            .namespace("default")
            .task_queue(queue)
            .data_converter(converter)
            .register_workflow::<Echo>()?
            .build();
        let replay = WorkflowReplayer::new(options)?;
        let result = replay.replay_workflow(History { events }.into()).await;
        if args[3] == "corrupt" {
            assert!(
                matches!(
                    result,
                    Err(WorkflowReplayError::Replay(
                        WorkflowReplayFailure::Nondeterminism { .. }
                    ))
                ),
                "expected nondeterminism after changing category, got {result:?}"
            );
        } else {
            result?;
        }
    }
    Ok(())
}
