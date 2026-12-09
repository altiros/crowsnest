import Foundation
import Testing
@testable import CrowsnestKit

@Suite("Core 1.0 Features")
struct Core10Tests {
    @Test func parsesWatchEvents() {
        let json = #"{"type":"MODIFIED","object":{"metadata":{"name":"web-1","namespace":"default","resourceVersion":"99"}}}"#
        let event = KubeClient.parseWatchLine(Data(json.utf8), kind: .pods)
        #expect(event?.type == .modified)
        #expect(event?.object.name == "web-1")
        #expect(event?.object.namespace == "default")
        #expect(event?.object.kind == "Pod")
        #expect(event?.object.resourceVersion == "99")
    }

    @Test func parsesBookmarkAndErrorWatchEvents() {
        let bookmark = #"{"type":"BOOKMARK","object":{"metadata":{"resourceVersion":"120"}}}"#
        #expect(KubeClient.parseWatchLine(Data(bookmark.utf8), kind: .pods)?.type == .bookmark)

        let errorEvent = #"{"type":"ERROR","object":{"kind":"Status","status":"Failure","code":410}}"#
        #expect(KubeClient.parseWatchLine(Data(errorEvent.utf8), kind: .pods)?.type == .error)
    }

    @Test func endpointSliceAndGatewayKindsAreDefined() {
        #expect(ResourceKind.builtin.contains(.endpointSlices))
        #expect(ResourceKind.endpointSlices.group == "discovery.k8s.io")
        #expect(ResourceKind.gatewayAPIKinds.map(\.kind) == ["GatewayClass", "Gateway", "HTTPRoute", "GRPCRoute"])
        #expect(ResourceKind.gatewayAPIKinds.allSatisfy { $0.category == .network && $0.group == "gateway.networking.k8s.io" })
    }

    @Test func cronJobSuspendAndNodeDrainOnDemoCluster() async throws {
        let client = try KubeClient(config: .demo)
        defer { Task { await client.shutdown() } }

        let listResult = try await client.listWithVersion(.pods)
        #expect(!listResult.items.isEmpty)
        #expect(listResult.resourceVersion != nil)

        let cronJobs = try await client.list(.cronJobs)
        if let cj = cronJobs.first {
            try await client.setSuspended(cronJob: cj.name, namespace: cj.namespace, true)
            let updated = try await client.get(.cronJobs, name: cj.name, namespace: cj.namespace)
            #expect(updated["spec.suspend"]?.bool == true)

            try await client.setSuspended(cronJob: cj.name, namespace: cj.namespace, false)
            let resumed = try await client.get(.cronJobs, name: cj.name, namespace: cj.namespace)
            #expect(resumed["spec.suspend"]?.bool == false)
        }

        let nodes = try await client.list(.nodes)
        if let worker = nodes.last {
            let result = try await client.drain(node: worker.name)
            let after = try await client.get(.nodes, name: worker.name, namespace: nil)
            #expect(after["spec.unschedulable"]?.bool == true)
            #expect(result.failed.isEmpty)
        }
    }
}
