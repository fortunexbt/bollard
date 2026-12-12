#if DEBUG
  import Foundation

  /// The renderer uses the same page selection and observation rules as a real scan.
  package enum DemoSamples {
    package static func scan(
      _ rows: [Workload], browsers: [Int: [String]], at date: Date
    ) -> Scan {
      var jobs = rows
      let listeners = jobs.flatMap(\.listeners)
      Workload.preparePages(&jobs, listeners: listeners)
      var catalog = SiteCatalog()
      return Scan(
        workloads: jobs, listeners: listeners, count: jobs.reduce(0) { $0 + $1.members.count },
        duration: 0.024, date: date, sites: catalog.update(rows: jobs, browsers: browsers, at: date)
      )
    }

    package static func system(
      cpu: Double, used: UInt64, received: Double, sent: Double
    ) -> SystemSample {
      SystemSample(
        hasRates: true, cpu: cpu, oneMinuteLoad: nil, memoryUsed: used, memoryTotal: 24_000_000_000,
        compressed: 1_200_000_000, pressure: .normal, swap: 0, received: received, sent: sent)
    }

    package static func sample(cpu: Double, memory: UInt64) -> Sample {
      Sample(cpu: cpu, memory: memory)
    }

    package static func readings(_ rows: [Workload]) -> [ProcessReading] {
      rows.flatMap { row in
        row.members.map { p in
          ProcessReading(
            id: p.identity, name: p.comm, cpu: p.cpu, resident: p.resident ?? p.memory,
            system: row.section == .system)
        }
      }
    }

    package static func session(id: UUID, name: String, date: Date) -> AgentSession {
      AgentSession(id: id, name: name, status: "Working", updated: date)
    }

    package static func preview(id: UUID, title: String, url: URL, date: Date) -> SharedPreview {
      SharedPreview(id: id, date: date, title: title, url: url)
    }
    package static func agentVisit(_ url: URL, date: Date, project: String, agent: String)
      -> AgentVisit
    {
      AgentVisit(url: url, date: date, project: project, agent: agent)
    }
    package static func agentShot(
      _ url: URL, date: Date, project: String, agent: String, sent: Bool, hidden: Int
    ) -> AgentShot {
      AgentShot(
        url: url, date: date, project: project, agent: agent, sent: sent, hidden: hidden,
        inline: false)
    }
  }
#endif
