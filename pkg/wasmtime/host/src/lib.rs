use prost::Message;
use std::{
    collections::{HashMap, HashSet},
    hash::{Hash, Hasher},
    sync::{
        Arc, LazyLock, Mutex,
        atomic::{AtomicU64, Ordering},
    },
};
use wasmtime::{
    Config, Engine, Store, StoreLimits, StoreLimitsBuilder,
    component::{Component, HasSelf, Linker, ResourceAny},
};

wasmtime::component::bindgen!({ path: "wit", world: "workflow-module" });
use temporal::workflow_runtime::{types::*, workflow_host};

#[derive(Message)]
struct ActivationReply {
    #[prost(bytes, repeated, tag = "1")]
    commands: Vec<Vec<u8>>,
    #[prost(bytes, optional, tag = "2")]
    completed: Option<Vec<u8>>,
    #[prost(bytes, optional, tag = "3")]
    failed: Option<Vec<u8>>,
    #[prost(message, repeated, tag = "4")]
    updates: Vec<UpdateReply>,
    #[prost(bytes, optional, tag = "5")]
    answer: Option<Vec<u8>>,
    #[prost(bytes, optional, tag = "6")]
    rejected: Option<Vec<u8>>,
    #[prost(string, optional, tag = "7")]
    details: Option<String>,
}

#[derive(Message)]
struct UpdateReply {
    #[prost(string, tag = "1")]
    instance: String,
    #[prost(bytes, optional, tag = "2")]
    value: Option<Vec<u8>>,
    #[prost(bytes, optional, tag = "3")]
    failure: Option<Vec<u8>>,
}

struct Host {
    reply: ActivationReply,
    limits: StoreLimits,
}

impl temporal::workflow_runtime::types::Host for Host {}

impl workflow_host::Host for Host {
    fn set_current_details(&mut self, details: String) {
        self.reply.details = Some(details);
    }
    fn patch_activation(&mut self, _: String) -> bool {
        // The guest handles replay notifications. New patches default to active.
        true
    }
    fn push_command(&mut self, command: Vec<u8>) {
        self.reply.commands.push(command);
    }
}

struct Instance {
    store: Store<Host>,
    bindings: WorkflowModule,
    resource: ResourceAny,
    handlers: Vec<RoutineId>,
}

struct Module {
    component: Component,
    linker: Linker<Host>,
    instance: Option<Instance>,
    names: HashSet<String>,
}

impl Module {
    fn compile(bytes: &[u8]) -> Option<Self> {
        let engine = Engine::new(
            Config::new()
                .wasm_component_model(true)
                .consume_fuel(true)
                .cranelift_opt_level(wasmtime::OptLevel::None),
        )
        .ok()?;
        let component = Component::from_binary(&engine, bytes).ok()?;
        let mut linker = Linker::new(&engine);
        WorkflowModule::add_to_linker::<_, HasSelf<_>>(&mut linker, |data| data).ok()?;
        let mut module = Self {
            component,
            linker,
            instance: None,
            names: HashSet::new(),
        };
        let (mut store, bindings) = module.fresh()?;
        let definitions = bindings
            .temporal_workflow_runtime_workflow_guest()
            .call_list_workflows(&mut store)
            .ok()?;
        if definitions.is_empty()
            || definitions.iter().any(|d| {
                d.workflow_type.is_empty() || !module.names.insert(d.workflow_type.clone())
            })
        {
            return None;
        }
        Some(module)
    }

    fn fresh(&self) -> Option<(Store<Host>, WorkflowModule)> {
        let mut store = Store::new(
            self.component.engine(),
            Host {
                reply: ActivationReply::default(),
                limits: StoreLimitsBuilder::new().memory_size(64 << 20).build(),
            },
        );
        store.limiter(|host| &mut host.limits);
        store.set_fuel(100_000_000).ok()?;
        let bindings =
            WorkflowModule::instantiate(&mut store, &self.component, &self.linker).ok()?;
        Some((store, bindings))
    }

    fn start(&mut self, init: WorkflowInit) -> Option<()> {
        self.instance = None;
        let (mut store, bindings) = self.fresh()?;
        let resource = bindings
            .temporal_workflow_runtime_workflow_guest()
            .call_instantiate_workflow(&mut store, &init)
            .ok()?
            .ok()?;
        self.instance = Some(Instance {
            store,
            bindings,
            resource,
            handlers: Vec::new(),
        });
        Some(())
    }
}

impl Instance {
    fn activate(&mut self, activation: &[u8]) -> Option<Vec<u8>> {
        let guest = self
            .bindings
            .temporal_workflow_runtime_workflow_guest()
            .workflow_instance();
        let result = guest
            .call_activate(&mut self.store, self.resource, &activation.to_vec())
            .ok()?
            .ok()?;
        for job in result.job_results {
            match job {
                ActivationJobResult::None => {}
                ActivationJobResult::StartedRoutine(h) => self.handlers.push(h.routine_id),
                ActivationJobResult::QueryResponse(query) => {
                    let reply = &mut self.store.data_mut().reply;
                    match query.response {
                        Ok(value) => reply.answer = Some(value),
                        Err(failure) => reply.rejected = Some(failure),
                    }
                    return Some(std::mem::take(reply).encode_to_vec());
                }
                ActivationJobResult::UpdateRejected(failure) => {
                    let reply = &mut self.store.data_mut().reply;
                    reply.rejected = Some(failure);
                    return Some(std::mem::take(reply).encode_to_vec());
                }
            }
        }

        loop {
            let mut progress = false;
            for id in std::mem::take(&mut self.handlers) {
                let poll = guest
                    .call_poll_routine(&mut self.store, self.resource, id)
                    .ok()?
                    .ok()?;
                progress |= poll.made_progress;
                match poll.completion {
                    None => self.handlers.push(id),
                    Some(RoutineCompletion::Signal(SignalRoutineCompletion::Succeeded)) => {
                        progress = true
                    }
                    Some(RoutineCompletion::Update(update)) => {
                        let reply = match update {
                            UpdateRoutineCompletion::Completed(u) => UpdateReply {
                                instance: u.protocol_instance_id,
                                value: Some(u.value),
                                failure: None,
                            },
                            UpdateRoutineCompletion::Rejected(u) => UpdateReply {
                                instance: u.protocol_instance_id,
                                value: None,
                                failure: Some(u.failure),
                            },
                        };
                        self.store.data_mut().reply.updates.push(reply);
                        progress = true;
                    }
                    _ => return None,
                }
            }
            let poll = guest
                .call_poll_routine(&mut self.store, self.resource, 0)
                .ok()?
                .ok()?;
            let reply = &mut self.store.data_mut().reply;
            match poll.completion? {
                RoutineCompletion::Main(MainRoutineCompletion::Blocked) => {
                    if !self.handlers.is_empty() && (poll.made_progress || progress) {
                        continue;
                    }
                }
                RoutineCompletion::Main(MainRoutineCompletion::Terminal(outcome)) => {
                    match outcome {
                        TerminalOutcome::Completed(payload) => reply.completed = Some(payload),
                        TerminalOutcome::Failed(failure) => reply.failed = Some(failure),
                        _ => return None,
                    }
                }
                _ => return None,
            }
            return Some(std::mem::take(reply).encode_to_vec());
        }
    }
}

type Modules = HashMap<u64, Arc<Mutex<Module>>>;
static MODULES: LazyLock<Mutex<Modules>> = LazyLock::new(Default::default);
static NEXT: AtomicU64 = AtomicU64::new(1);

fn module(id: u64) -> Option<Arc<Mutex<Module>>> {
    MODULES.lock().ok()?.get(&id).cloned()
}

// Blood passes a borrowed (pointer, length) pair per slice. The borrow lasts one call.
unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> &'a [u8] {
    if len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(ptr, len) }
    }
}

// Match Core's str_to_randomness_seed, including Rust's str hash terminator.
#[unsafe(no_mangle)]
unsafe extern "C" fn tb_seed(ptr: *const u8, len: usize) -> u64 {
    let mut hasher = siphasher::sip::SipHasher13::new();
    String::from_utf8_lossy(unsafe { bytes(ptr, len) }).hash(&mut hasher);
    hasher.finish()
}

#[unsafe(no_mangle)]
unsafe extern "C" fn tb_component(ptr: *const u8, len: usize) -> u64 {
    let Some(component) = Module::compile(unsafe { bytes(ptr, len) }) else {
        return 0;
    };
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    let Ok(mut modules) = MODULES.lock() else {
        return 0;
    };
    modules.insert(id, Arc::new(Mutex::new(component)));
    id
}

#[unsafe(no_mangle)]
extern "C" fn tb_drop(id: u64) {
    if let Ok(mut modules) = MODULES.lock() {
        modules.remove(&id);
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn tb_start(
    id: u64,
    name: *const u8,
    name_len: usize,
    ns: *const u8,
    n: usize,
    queue: *const u8,
    q: usize,
    run: *const u8,
    r: usize,
    init: *const u8,
    len: usize,
) -> bool {
    let Some(module) = module(id) else {
        return false;
    };
    let Ok(mut module) = module.lock() else {
        return false;
    };
    let text = |ptr, len| String::from_utf8_lossy(unsafe { bytes(ptr, len) }).into_owned();
    if !module.names.contains(&text(name, name_len)) {
        return false;
    }
    module
        .start(WorkflowInit {
            namespace: text(ns, n),
            task_queue: text(queue, q),
            run_id: text(run, r),
            initialize_workflow: unsafe { bytes(init, len) }.to_vec(),
        })
        .is_some()
}

#[unsafe(no_mangle)]
unsafe extern "C" fn tb_activate(
    id: u64,
    data: *const u8,
    len: usize,
    output: *mut u8,
    capacity: usize,
    written: *mut u64,
) -> i32 {
    let Some(module) = module(id) else { return 0 };
    let Ok(mut module) = module.lock() else {
        return 0;
    };
    let Some(instance) = module.instance.as_mut() else {
        return 0;
    };
    let Some(reply) = instance.activate(unsafe { bytes(data, len) }) else {
        return 0;
    };
    if reply.len() > capacity {
        return -1;
    }
    unsafe {
        if !reply.is_empty() {
            std::ptr::copy_nonoverlapping(reply.as_ptr(), output, reply.len());
        }
        *written = reply.len() as u64;
    }
    1
}
