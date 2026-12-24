mod approval;
mod codec;
mod deployment;
mod ids;
mod interceptor;
mod lifecycle;
mod shop;
use temporalio_client::{
    Client, ClientOptions, Connection, ConnectionOptions, Url, WorkflowExecuteUpdateOptions,
    WorkflowGetResultOptions, WorkflowQueryOptions, WorkflowSignalOptions, WorkflowStartOptions,
};
use temporalio_macros::{workflow, workflow_methods};
use temporalio_sdk::{
    Runtime, SyncWorkflowContext, Worker, WorkerOptions, WorkflowContext, WorkflowContextView,
    WorkflowResult,
};

#[workflow]
#[derive(Default)]
pub struct Counter {
    value: i64,
    done: bool,
}

#[workflow_methods]
impl Counter {
    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, value: i64) -> WorkflowResult<i64> {
        ctx.state_mut(|s| s.value += value);
        ctx.wait_condition(|s| s.done || s.value >= 100).await?;
        let handlers = ctx.clone();
        ctx.wait_condition(move |_| handlers.all_handlers_finished())
            .await?;
        Ok(ctx.state(|s| s.value))
    }

    #[signal]
    pub async fn delayed_add(ctx: &mut WorkflowContext<Self>, amount: i64) {
        ctx.timer(std::time::Duration::from_secs(1)).await;
        ctx.state_mut(|s| s.value += amount);
    }

    #[query]
    pub fn count(&self, _ctx: &WorkflowContextView, _unused: i64) -> i64 {
        self.value
    }

    #[signal]
    pub fn add(&mut self, _ctx: &mut SyncWorkflowContext<Self>, delta: i64) {
        self.value += delta;
    }

    #[signal]
    pub fn finish(&mut self, _ctx: &mut SyncWorkflowContext<Self>, _reason: String) {
        self.done = true;
    }

    #[update_validator(set)]
    fn validate(
        &self,
        _ctx: &WorkflowContextView,
        value: &i64,
    ) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        if *value < 0 {
            Err("the counter cannot be negative".into())
        } else {
            Ok(())
        }
    }

    #[update_validator(deposit)]
    fn validate_deposit(
        &self,
        _ctx: &WorkflowContextView,
        amount: &i64,
    ) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        if *amount <= 0 {
            return Err("deposit must be positive".into());
        }
        Ok(())
    }

    #[update]
    pub async fn deposit(ctx: &mut WorkflowContext<Self>, amount: i64) -> i64 {
        ctx.timer(std::time::Duration::from_secs(2)).await;
        ctx.state_mut(|s| s.value += amount);
        ctx.state(|s| s.value)
    }

    #[update]
    pub async fn reserve(
        ctx: &mut WorkflowContext<Self>,
        amount: i64,
    ) -> Result<i64, Box<dyn std::error::Error + Send + Sync>> {
        ctx.state_mut(|s| s.value += amount);
        let delay = if amount == 10 { 4 } else { 1 };
        ctx.timer(std::time::Duration::from_secs(delay)).await;
        if amount == 10 {
            ctx.timer(std::time::Duration::from_secs(1)).await;
        }
        if amount < 0 {
            return Err(
                temporalio_common::error::ApplicationFailure::builder("reservation declined")
                    .type_name("BloodError".to_string())
                    .non_retryable(true)
                    .build()
                    .into(),
            );
        }
        Ok(ctx.state_mut(|s| {
            s.value += 1;
            s.value
        }))
    }

    #[update]
    pub fn set(&mut self, _ctx: &mut SyncWorkflowContext<Self>, value: i64) -> i64 {
        self.value = value;
        value
    }
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().collect();
    let runtime = Runtime::from_current_tokio(Default::default())?;
    let coded = args[2].starts_with("parity-codec-");
    let converter = if coded {
        codec::converter()
    } else {
        Default::default()
    };
    if args[1] == "replay" {
        use temporalio_sdk::workflow_replayer::{WorkflowReplayer, WorkflowReplayerOptions};
        let options = WorkflowReplayerOptions::new()
            .namespace("default")
            .task_queue(args[2].clone())
            .data_converter(converter)
            .register_workflow::<deployment::Route>()?
            .register_workflow::<Counter>()?
            .register_workflow::<ids::Ids>()?
            .register_workflow::<approval::Approval>()?
            .register_workflow::<shop::Quote>()?
            .register_workflow::<shop::Review>()?
            .register_workflow::<shop::Checkout>()?
            .register_workflow::<shop::LocalPrice>()?
            .register_workflow::<lifecycle::Lifecycle>()?
            .workflow_interceptor(interceptor::stamp('A'))
            .workflow_interceptor(interceptor::stamp('B'))
            .build();
        let replay = WorkflowReplayer::new(options)?;
        use prost::Message;
        use std::io::Read;
        use temporalio_common::protos::temporal::api::history::v1::History;
        let mut data = Vec::new();
        std::io::stdin().read_to_end(&mut data)?;
        replay
            .replay_workflow(History::decode(&data[..])?.into())
            .await?;
        return Ok(());
    }
    let url = Url::parse(&format!("http://127.0.0.1:{}", args[1]))?;
    let conn = Connection::connect(ConnectionOptions::new(url).build()).await?;
    let client = Client::new(
        conn,
        ClientOptions::new("default")
            .data_converter(converter)
            .build(),
    )?;
    if args.get(3).is_some_and(|mode| mode == "history") {
        use std::io::Write;
        let handle = client.get_workflow_handle::<temporalio_client::UntypedWorkflow>(&args[2]);
        let history = handle.fetch_history(Default::default()).to_json().await?;
        std::io::stdout().write_all(&history)?;
        return Ok(());
    }
    let queue = args[2].clone();
    if args.get(3).is_some_and(|mode| mode == "deployment") {
        let build = args.get(4).ok_or("missing deployment build")?;
        return deployment::run(&runtime, client, queue, build).await;
    }
    if args.get(3).is_none() {
        let cold_restart = queue.starts_with("parity-tie-") || queue.starts_with("parity-reserve-");
        let mut options = WorkerOptions::new(queue)
            .register_workflow::<Counter>()?
            .register_workflow::<ids::Ids>()?
            .register_workflow::<approval::Approval>()?
            .register_workflow::<shop::Quote>()?
            .register_workflow::<shop::Review>()?
            .register_workflow::<shop::Checkout>()?
            .register_workflow::<shop::LocalPrice>()?
            .register_workflow::<lifecycle::Lifecycle>()?
            .workflow_interceptor(interceptor::stamp('A'))
            .workflow_interceptor(interceptor::stamp('B'))
            .register_activities(lifecycle::Inventory)
            .register_activities(approval::Reminders)
            .register_activities(shop::Catalog)
            .build();
        // Both events must be available to the next worker without waiting
        // for a sticky task assigned to the stopped worker to time out.
        if cold_restart {
            options.max_cached_workflows = 0;
        }
        Worker::new(&runtime, client, options)?.run().await?;
        return Ok(());
    }
    let start = WorkflowStartOptions::new(queue.clone(), queue).build();
    let run = client.start_workflow(Counter::run, 5, start).await?;
    let query = || run.query(Counter::count, 0, WorkflowQueryOptions::default());
    assert_eq!(query().await?, 5);
    let set = |n| run.execute_update(Counter::set, n, WorkflowExecuteUpdateOptions::default());
    assert_eq!(set(11).await?, 11);
    assert!(format!("{:?}", set(-1).await.unwrap_err()).contains("the counter cannot be negative"));
    run.signal(Counter::add, 3, WorkflowSignalOptions::default())
        .await?;
    assert_eq!(query().await?, 14);
    run.signal(
        Counter::finish,
        "done".into(),
        WorkflowSignalOptions::default(),
    )
    .await?;
    assert_eq!(
        run.get_result(WorkflowGetResultOptions::default()).await?,
        14
    );
    Ok(())
}
