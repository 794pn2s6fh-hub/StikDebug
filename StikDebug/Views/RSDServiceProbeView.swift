import SwiftUI
import Foundation
import Dispatch
import idevice

struct RSDServiceProbeView: View {
    @State private var isRunning = false
    @State private var statuses: [String: String] = [:]
    @State private var probeLogs: [IPCProbeLogEntry] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Tests two separate paths: local Mach-name lookup on this iPhone, and the paired-device Remote Service Discovery (RSD) tunnel using the existing pairing file and LocalDevVPN. No XPC method or file-read request is sent.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Button {
                        probeAll()
                    } label: {
                        Label("Probe All Seven", systemImage: "play.fill")
                    }
                    .disabled(isRunning)

                    Button {
                        dumpRemoteCatalog()
                    } label: {
                        Label("Dump Paired Device RSD Catalog", systemImage: "list.bullet.rectangle")
                    }
                    .disabled(isRunning)
                } header: {
                    Text("Actions")
                }

                Section {
                    HStack {
                        Text("Live output from Try, Probe All Seven, and the RSD catalog dump.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        if !probeLogs.isEmpty {
                            Button("Clear", role: .destructive) {
                                probeLogs.removeAll()
                            }
                            .font(.footnote)
                        }
                    }

                    if probeLogs.isEmpty {
                        Text("No probe logs yet. Run a test above to see each step and its result here.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(probeLogs) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    if entry.isWarning {
                                        Text("WARNING")
                                            .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                            .foregroundStyle(.orange)
                                    }
                                }
                                Text(entry.message)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                } header: {
                    Text("Probe Logs")
                }

                Section("Services") {
                    ForEach(IPCProbeTarget.allCases) { target in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(target.title)
                                        .font(.body.weight(.medium))
                                    Text(target.serviceNames.joined(separator: ", "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Button("Try") {
                                    probe(target)
                                }
                                .buttonStyle(.bordered)
                                .disabled(isRunning)
                            }

                            if let status = statuses[target.id] {
                                Text(status)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }

                Section {
                    Text("A successful Mach lookup means launchd returned a send right; it does not prove the daemon will accept a valid request. A successful RSD TCP open confirms only that the advertised port accepted a connection. The RSD entitlement field is a required client entitlement when advertised, not the daemon's own entitlement. No file-read operation is sent.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("How to read the results")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("IPC Service Probe")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func probe(_ target: IPCProbeTarget) {
        runProbe(for: [target])
    }

    private func probeAll() {
        runProbe(for: IPCProbeTarget.allCases)
    }

    private func dumpRemoteCatalog() {
        guard !isRunning else { return }
        isRunning = true
        record("[IPC Probe] Requesting paired-device RSD service catalog.")

        IPCProbeRunner.queue.async {
            let lines = IPCProbeRunner.dumpRemoteCatalog()
            lines.forEach { self.record($0, warning: $0.localizedCaseInsensitiveContains("failed")) }
            self.record("[IPC Probe] RSD catalog dump finished.")
            DispatchQueue.main.async {
                isRunning = false
            }
        }
    }

    private func record(_ line: String, warning: Bool = false) {
        let entry = IPCProbeLogEntry(message: line, isWarning: warning)
        DispatchQueue.main.async {
            probeLogs.insert(entry, at: 0)
            if probeLogs.count > 300 {
                probeLogs.removeLast(probeLogs.count - 300)
            }
        }
    }

    private func runProbe(for targets: [IPCProbeTarget]) {
        guard !isRunning else { return }
        isRunning = true
        record("[IPC Probe] Starting probe for \(targets.count) service group(s).")
        for target in targets {
            statuses[target.id] = "Running…"
        }

        IPCProbeRunner.queue.async {
            let reports = IPCProbeRunner.probe(targets)
            for report in reports {
                self.record("[IPC Probe] ===== \(report.target.title) =====")
                report.lines.forEach { line in
                    self.record(line, warning: line.localizedCaseInsensitiveContains("failed") || line.localizedCaseInsensitiveContains("error"))
                }
                let machMatches = report.lines.filter { $0.contains("MACH LOOKUP OK:") }.count
                let advertised = report.lines.filter { $0.contains("RSD ADVERTISED:") }.count
                let tcpOpened = report.lines.filter { $0.contains("RSD TCP CONNECT OK:") }.count
                let summary = "Mach lookup: \(machMatches) · RSD advertised: \(advertised) · TCP opened: \(tcpOpened)"
                DispatchQueue.main.async {
                    statuses[report.target.id] = summary
                }
            }

            self.record("[IPC Probe] Probe run finished.")
            DispatchQueue.main.async {
                isRunning = false
            }
        }
    }
}

private struct IPCProbeLogEntry: Identifiable {
    let id = UUID()
    let timestamp = Date()
    let message: String
    let isWarning: Bool
}

private struct IPCProbeTarget: Identifiable, CaseIterable {
    let id: String
    let title: String
    let serviceNames: [String]

    static let allCases: [IPCProbeTarget] = [
        IPCProbeTarget(
            id: "modelcatalogd",
            title: "modelcatalogd",
            serviceNames: ["com.apple.modelcatalog.catalog", "com.apple.modelcatalogd"]
        ),
        IPCProbeTarget(
            id: "gamepolicyd",
            title: "gamepolicyd",
            serviceNames: ["com.apple.gamepolicyd"]
        ),
        IPCProbeTarget(
            id: "assetsd",
            title: "assetsd",
            serviceNames: ["com.apple.assetsd"]
        ),
        IPCProbeTarget(
            id: "photolibraryd",
            title: "Photo Library",
            serviceNames: ["com.apple.photos.service"]
        ),
        IPCProbeTarget(
            id: "fileproviderd",
            title: "File Provider",
            serviceNames: ["com.apple.FileProvider"]
        ),
        IPCProbeTarget(
            id: "mobileassetd",
            title: "mobileassetd",
            serviceNames: ["com.apple.mobileassetd.v2", "com.apple.mobileassetd"]
        ),
        IPCProbeTarget(
            id: "lsd",
            title: "Launch Services (lsd)",
            serviceNames: [
                "com.apple.lsd.advertisingidentifiers",
                "com.apple.lsd.icons",
                "com.apple.lsd.mapdb",
                "com.apple.lsd.open",
                "com.apple.lsd.openurl",
                "com.apple.lsd.modifydb"
            ]
        )
    ]
}

private enum IPCProbeRunner {
    static let queue = DispatchQueue(label: "com.stikdebug.ipc-service-probe", qos: .userInitiated)

    static func probe(_ targets: [IPCProbeTarget]) -> [IPCProbeReport] {
        var reports = targets.map { target in
            IPCProbeReport(target: target, lines: localMachLookupLines(for: target))
        }

        do {
            try JITEnableContext.shared.withFreshDebugTunnel(hostname: "StikDebug") { adapter, handshake in
                let catalog = try readRemoteCatalog(using: handshake)
                for index in reports.indices {
                    let target = reports[index].target
                    reports[index].lines.append("[IPC Probe] Paired-device RSD lookup through LocalDevVPN/pairing file:")
                    let names = Set(target.serviceNames.map { $0.lowercased() })
                    let matches = catalog.filter { names.contains($0.name.lowercased()) }

                    if matches.isEmpty {
                        reports[index].lines.append("[IPC Probe] RSD NOT ADVERTISED: none of the candidate names for \(target.title) is present in the paired device's RSD catalog. No remote socket attempt was made.")
                        continue
                    }

                    for service in matches {
                        let entitlement = service.requiredEntitlement.isEmpty ? "<not advertised>" : service.requiredEntitlement
                        reports[index].lines.append("[IPC Probe] RSD ADVERTISED: \(service.name), port=\(service.port), UsesRemoteXPC=\(service.usesRemoteXPC), required-client-entitlement=\(entitlement), version=\(service.serviceVersion).")
                        do {
                            try openAndCloseRemotePort(service.port, using: adapter)
                            reports[index].lines.append("[IPC Probe] RSD TCP CONNECT OK: \(service.name) on port \(service.port). Socket was closed without sending a protocol payload.")
                        } catch {
                            reports[index].lines.append("[IPC Probe] RSD TCP CONNECT FAILED: \(service.name): \(error.localizedDescription)")
                        }
                    }
                }
            }
        } catch {
            for index in reports.indices {
                reports[index].lines.append("[IPC Probe] RSD lookup failed: \(error.localizedDescription). Check LocalDevVPN and the pairing file.")
            }
        }

        for index in reports.indices {
            reports[index].lines.append("[IPC Probe] Finished \(reports[index].target.title). Port lookup / TCP reachability is not proof of permission to invoke daemon operations or read files.")
        }
        return reports
    }

    private static func localMachLookupLines(for target: IPCProbeTarget) -> [String] {
        var lines = [String]()
        if target.id == "modelcatalogd" {
            lines.append("[IPC Probe] Research note: com.apple.modelcatalog.catalog is the Model Catalog XPC name seen in iOS app logs; Apple Developer Forums reports sandbox lookup error 159 for an ordinary app. The daemon-label alias is tested separately.")
        } else if target.id == "gamepolicyd" {
            lines.append("[IPC Probe] Research note: gamepolicyd is a documented daemon, but I could not verify a published MachServices name. com.apple.gamepolicyd is an experimental name guess, not a confirmed endpoint.")
        } else if target.id == "assetsd" {
            lines.append("[IPC Probe] Research note: com.apple.assetsd appears in an iOS 27 simulator service catalog and iOS 18 entitlement data; physical-device Mach lookup remains unverified.")
        } else if target.id == "photolibraryd" || target.id == "fileproviderd" || target.id == "mobileassetd" {
            lines.append("[IPC Probe] Research note: candidate Mach names are drawn from published iOS 16.1 app-sandbox reachability data; the device OS version and current sandbox policy may differ.")
        } else if target.id == "lsd" {
            lines.append("[IPC Probe] Research note: advertisingidentifiers, icons, mapdb, and open/openurl appear in published iOS 16.1 app-sandbox reachability data. modifydb is an additional candidate and may be entitlement-restricted.")
        }
        lines.append("[IPC Probe] Local Mach lookup on this device:")

        var localMatches = [String]()
        for name in target.serviceNames {
            var port: UInt32 = 0
            let status = name.withCString { bootstrapLookUp(localBootstrapPort, $0, &port) }
            if status == 0 {
                localMatches.append(name)
                let releaseStatus = machPortDeallocate(localMachTaskSelf, port)
                lines.append("[IPC Probe] MACH LOOKUP OK: \(name); send-right acquired and released (deallocate=\(releaseStatus)).")
            } else {
                lines.append("[IPC Probe] MACH LOOKUP unavailable: \(name); bootstrap status=\(status).")
            }
        }

        if localMatches.isEmpty {
            lines.append("[IPC Probe] No candidate Mach name was reachable from this app's local bootstrap namespace.")
        }
        return lines
    }

    static func dumpRemoteCatalog() -> [String] {
        do {
            return try JITEnableContext.shared.withFreshDebugTunnel(hostname: "StikDebug") { _, handshake in
                let services = try readRemoteCatalog(using: handshake)
                var lines = ["[IPC Probe] Paired device advertises \(services.count) RSD service(s):"]
                for service in services.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
                    let entitlement = service.requiredEntitlement.isEmpty ? "<not advertised>" : service.requiredEntitlement
                    lines.append("[IPC Probe] RSD: \(service.name) | port=\(service.port) | RemoteXPC=\(service.usesRemoteXPC) | required-client-entitlement=\(entitlement) | version=\(service.serviceVersion)")
                }
                return lines
            }
        } catch {
            return ["[IPC Probe] RSD catalog dump failed: \(error.localizedDescription). Check LocalDevVPN and the pairing file."]
        }
    }

    private static func readRemoteCatalog(using handshake: OpaquePointer) throws -> [RemoteServiceEntry] {
        var rawServices: UnsafeMutablePointer<CRsdServiceArray>?
        if let ffiError = rsd_get_services(handshake, &rawServices) {
            throw consumeError(ffiError, fallback: "Failed to read the RSD service catalog")
        }
        guard let rawServices else {
            throw probeError("RSD returned no service catalog.")
        }
        defer { rsd_free_services(rawServices) }

        let serviceArray = rawServices.pointee
        guard serviceArray.count == 0 || serviceArray.services != nil else {
            throw probeError("RSD returned an invalid service catalog.")
        }

        var result = [RemoteServiceEntry]()
        if let services = serviceArray.services {
            for index in 0..<Int(serviceArray.count) {
                let item = services[index]
                let name = item.name.map { String(cString: $0) } ?? ""
                guard !name.isEmpty else { continue }
                let entitlement = item.entitlement.map { String(cString: $0) } ?? ""
                result.append(
                    RemoteServiceEntry(
                        name: name,
                        requiredEntitlement: entitlement,
                        port: item.port,
                        usesRemoteXPC: item.uses_remote_xpc,
                        serviceVersion: item.service_version
                    )
                )
            }
        }
        return result
    }

    private static func openAndCloseRemotePort(_ port: UInt16, using adapter: OpaquePointer) throws {
        var stream: OpaquePointer?
        if let ffiError = adapter_connect(adapter, port, &stream) {
            throw consumeError(ffiError, fallback: "Could not open the advertised RSD service port")
        }
        guard let stream else {
            throw probeError("The transport returned no stream handle.")
        }
        idevice_stream_free(stream)
    }

    private static func consumeError(_ ffiError: UnsafeMutablePointer<IdeviceFfiError>, fallback: String) -> NSError {
        let code = Int(ffiError.pointee.code)
        let detail = ffiError.pointee.message.map { String(cString: $0) } ?? fallback
        idevice_error_free(ffiError)
        return probeError("\(fallback) (\(code)): \(detail)")
    }

    private static func probeError(_ message: String) -> NSError {
        NSError(domain: "StikDebug.IPCProbe", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private struct IPCProbeReport {
    let target: IPCProbeTarget
    var lines: [String]
}

private struct RemoteServiceEntry {
    let name: String
    let requiredEntitlement: String
    let port: UInt16
    let usesRemoteXPC: Bool
    let serviceVersion: Int64
}

@_silgen_name("bootstrap_port")
private var localBootstrapPort: UInt32

@_silgen_name("bootstrap_look_up")
private func bootstrapLookUp(
    _ bootstrapPort: UInt32,
    _ serviceName: UnsafePointer<CChar>,
    _ servicePort: UnsafeMutablePointer<UInt32>
) -> Int32

@_silgen_name("mach_task_self_")
private var localMachTaskSelf: UInt32

@_silgen_name("mach_port_deallocate")
private func machPortDeallocate(_ task: UInt32, _ name: UInt32) -> Int32
