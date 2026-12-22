use std::{sync::Arc, time::Duration};
use temporalio_client::Client;
use temporalio_common::worker::{
    VersioningBehavior, WorkerDeploymentOptions, WorkerDeploymentVersion,
};
use temporalio_macros::{activities, workflow, workflow_methods};
use temporalio_sdk::{
    ActivityOptions, Runtime, Worker, WorkerOptions, WorkflowContext, WorkflowResult,
    activities::{ActivityContext, ActivityError},
};

pub struct Release(String);

#[activities]
impl Release {
    #[activity(name = "ReportBuild")]
    pub async fn report(
        self: Arc<Self>,
        _ctx: ActivityContext,
        label: String,
    ) -> Result<String, ActivityError> {
        Ok(format!("{label} on {}", self.0))
    }
}

#[workflow]
#[derive(Default)]
pub struct Route;

#[workflow_methods]
impl Route {
    #[run]
    pub async fn run(ctx: &mut WorkflowContext<Self>, label: String) -> WorkflowResult<String> {
        Ok(ctx
            .execute_activity(
                Release::report,
                label,
                ActivityOptions::start_to_close_timeout(Duration::from_secs(10)),
            )
            .await?)
    }
}

pub async fn run(
    runtime: &Runtime,
    client: Client,
    queue: String,
    build: &str,
) -> Result<(), Box<dyn std::error::Error>> {
    let behavior = match build {
        "stable" => VersioningBehavior::Pinned,
        "canary" => VersioningBehavior::AutoUpgrade,
        _ => return Err("unknown deployment version".into()),
    };
    let version = WorkerDeploymentVersion::builder()
        .deployment_name(queue.clone())
        .build_id(build)
        .build();
    let options = WorkerOptions::new(queue)
        .deployment_options(
            WorkerDeploymentOptions::new(version)
                .use_worker_versioning(true)
                .default_versioning_behavior(behavior)
                .build(),
        )
        .register_workflow::<Route>()?
        .register_activities(Release(build.to_owned()))
        .build();
    Worker::new(runtime, client, options)?.run().await?;
    Ok(())
}
