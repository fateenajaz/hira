import Foundation

/// The single production assembly point for reviewed multi-step tasks.
/// Keeping this graph in one place prevents the planner, executor, and UI from
/// accidentally receiving different runtime instances.
@MainActor
struct TaskOrchestrationComposition {
    let executor: RuntimeTaskCapabilityExecutor
    let orchestrator: TaskOrchestrator

    init(files: HiraRuntime, photos: PhotosRuntime, productivity: ProductivityRuntime,
         automation: AutomationRuntime, uiAgent: AgentExecutionLoop,
         planner: any TaskPlanning, refiner: (any TaskPlanRefining)? = nil,
         store: RuntimeStore?, settings: HiraSettings? = nil) {
        executor = RuntimeTaskCapabilityExecutor(files: files, photos: photos,
            productivity: productivity, automation: automation, uiAgent: uiAgent,
            defaultCollision: { settings?.collisionPolicy ?? .keepBoth })
        orchestrator = TaskOrchestrator(planner: planner, executor: executor,
            refiner: refiner, store: store, settings: settings)
    }
}
