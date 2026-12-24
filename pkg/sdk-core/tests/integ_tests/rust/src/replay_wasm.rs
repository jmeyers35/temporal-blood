use temporalio_client::{
    Client, ClientOptions, Connection, ConnectionOptions, UntypedWorkflow, Url,
};
use temporalio_sdk::{
    WasmWorkflowComponent,
    workflow_replayer::{WorkflowReplayer, WorkflowReplayerOptions},
};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args = std::env::args().collect::<Vec<_>>();
    let url = Url::parse(&format!("http://127.0.0.1:{}", args[1]))?;
    let conn = Connection::connect(ConnectionOptions::new(url).build()).await?;
    let client = Client::new(conn, ClientOptions::new("default").build())?;
    let handle = client.get_workflow_handle::<UntypedWorkflow>(&args[2]);
    let history = handle.fetch_history(Default::default());
    let options = WorkflowReplayerOptions::new()
        .namespace("default")
        .task_queue(args[2].clone())
        .register_wasm_workflow(WasmWorkflowComponent::from_file("guest", &args[3])?)
        .build();
    WorkflowReplayer::new(options)?
        .replay_workflow(history)
        .await?;
    Ok(())
}
