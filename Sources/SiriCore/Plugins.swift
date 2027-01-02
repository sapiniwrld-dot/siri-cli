import Foundation

/// A plugin is a Markdown file with know-how, in the common SKILL.md format:
/// a header with `name`, `description` and optional `keywords`, then the text.
/// It only adds text to a request. It cannot run anything or grant permissions.
public struct Plugin: Sendable, Equatable {
    public let name: String
    public let description: String
    let keywords: [String]
    let text: String
    public var builtIn = false

    static let maxText = 4_000

    init(name: String, description: String, keywords: [String], text: String, builtIn: Bool = false) {
        (self.name, self.description, self.keywords, self.text, self.builtIn) = (name, description, keywords, text, builtIn)
    }

    /// Reads a SKILL.md. Throws a readable error when it is not usable.
    init(markdown: String) throws {
        let lines = markdown.replacing("\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { throw ToolError("The file needs a header between two --- lines, with name and description.") }
        var header: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":"), line.first?.isWhitespace == false else { continue }
            header[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        }
        guard let name = header["name"], name.range(of: #"^[a-z0-9][a-z0-9-]{0,39}$"#, options: .regularExpression) != nil else { throw ToolError("The name may use only small letters, digits and hyphens.") }
        guard let description = header["description"], !description.isEmpty else { throw ToolError("The header needs a description.") }
        let text = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ToolError("The file has no text after its header.") }
        guard text.count <= Self.maxText else { throw ToolError("The text is \(text.count) characters long. The limit is \(Self.maxText), because the model's memory is small.") }
        let words = header["keywords"].map { $0.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " []\"'")).lowercased() }.filter { !$0.isEmpty } }
        // Without keywords, only its name brings a plugin up.
        self.init(name: name, description: description, keywords: words ?? [name, name.replacing("-", with: " ")], text: text)
    }

    /// How many of its keywords appear in the message as whole words.
    func matches(in message: String) -> Int {
        let words = " " + message.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined().split(separator: " ").joined(separator: " ") + " "
        return Set(keywords).filter { words.contains(" \($0) ") || words.contains(" \($0)s ") }.count
    }
}

/// Plugins the user added, in `~/.siri-cli/plugins/NAME/SKILL.md`, and the built-in ones.
public struct PluginStore: Sendable {
    let folder: URL

    public init(folder: URL = appFolder.appendingPathComponent("plugins")) { self.folder = folder }

    /// An added plugin replaces a built-in one with the same name.
    public var all: [Plugin] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let added = names.sorted().compactMap { try? Self.read(folder.appendingPathComponent($0)) }
        return added + builtInPlugins.filter { plugin in !added.contains { $0.name == plugin.name } }
    }

    /// Reads a plugin from a folder with a SKILL.md, or from the file itself.
    public static func read(_ url: URL) throws -> Plugin {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { throw ToolError("Nothing found at \(url.path).") }
        let file = isFolder.boolValue ? url.appendingPathComponent("SKILL.md") : url
        guard let size = try? FileManager.default.attributesOfItem(atPath: file.resolvingSymlinksInPath().path)[.size] as? Int, size < 100_000,
              let text = try? String(contentsOf: file, encoding: .utf8) else { throw ToolError("No readable SKILL.md there.") }
        return try Plugin(markdown: text)
    }

    /// Saves only the text; anything else in the plugin's folder is left behind.
    public func add(_ plugin: Plugin) throws {
        let header = "---\nname: \(plugin.name)\ndescription: \(plugin.description)\nkeywords: \(plugin.keywords.joined(separator: ", "))\n---\n"
        try writePrivately(Data((header + plugin.text + "\n").utf8), to: folder.appendingPathComponent(plugin.name).appendingPathComponent("SKILL.md"))
    }

    public func remove(_ name: String) throws {
        guard all.contains(where: { $0.name == name && !$0.builtIn }) else { throw ToolError("No added plugin is called \(name).") }
        try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }

    /// The plugin that fits a message best, if any. A library that a named file imports says more than the words of the message.
    public func best(for message: String, imports: [String] = []) -> Plugin? {
        all.first { plugin in imports.contains { plugin.keywords.contains($0.lowercased()) } } ?? all.map { ($0, $0.matches(in: message)) }.filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
    }
}

extension Plugin {
    /// The message with this plugin's text after it.
    public func added(to message: String) -> String {
        "\(message)\n\n[Reference notes on \(name). Use them if they help. Do not mention them.]\n\(text)"
    }

    /// All of the text, for the user to check before adding it.
    public var preview: [String] { ["\(name): \(description)", ""] + text.components(separatedBy: "\n") }
}

let builtInPlugins = [
    Plugin(name: "architecture", description: "Designing systems: services, databases, queues, caching, scaling", keywords: ["architecture", "system design", "scalable", "scale", "scaling", "microservice", "monolith", "load balancer", "cache", "caching", "message queue", "sharding", "replication", "high availability"], text: """
    - Start from needs: users, requests per second, data size, allowed delay, allowed downtime. Pick the simplest design that meets them.
    - Default for a new product: one application (monolith) with clear modules, one relational database (PostgreSQL), object storage for files. Split off a service only when a part needs its own scaling, team or release cycle.
    - Scale in this order: fix slow queries and add indexes; cache; run more copies of a stateless app behind a load balancer; add read replicas; split (shard) data last.
    - Stateless app servers keep sessions in a shared store such as Redis, so any copy can serve any request.
    - Cache-aside: read the cache, on a miss read the database and fill the cache with an expiry time. The hard part is stale data.
    - Queues move slow work (email, video) out of the request. Messages can arrive twice, so consumers must be idempotent.
    - Relational: transactions, joins, unknown queries. Key-value or document: known access by key at very large scale.
    - Replication copies the same data for reads and failover. Sharding splits different data over machines for writes and size.
    - Avoid single points of failure: two or more copies in different zones, health checks, timeouts, retries with backoff.
    - Explain a design as: needs, components, how one request flows, how data is stored, what fails and what then, trade-offs.
    """, builtIn: true),
    Plugin(name: "cloud", description: "AWS, Azure, Google Cloud, containers, Terraform", keywords: ["cloud", "aws", "azure", "gcp", "google cloud", "ec2", "s3", "lambda", "iam", "vpc", "kubernetes", "docker", "terraform", "serverless", "container"], text: """
    - Same thing in AWS / Azure / Google Cloud. Virtual machine: EC2 / Virtual Machines / Compute Engine. Files: S3 / Blob Storage / Cloud Storage. Functions: Lambda / Functions / Cloud Run functions. Managed SQL: RDS / Azure SQL / Cloud SQL. Kubernetes: EKS / AKS / GKE. Containers without servers: Fargate / Container Apps / Cloud Run. Private network: VPC / Virtual Network / VPC.
    - A region is a location; zones are separate data centers inside it. Use two or more zones for availability.
    - Choose: function for short event-driven work; container service for web apps; virtual machine for full control or special software; Kubernetes only with many services and people to run it.
    - Access: give each person and program its own identity with the fewest permissions (least privilege). Use roles, not long-lived keys. Turn on MFA. Do not use the root account for daily work.
    - Never put keys in code or git. Use a secrets manager. A leaked key must be revoked, not only deleted.
    - Network: only the load balancer in public subnets; app and database in private subnets. An AWS security group is stateful and only allows; a network ACL is stateless and can also deny.
    - Cost: set a budget alert first. Common surprises are idle machines, NAT gateways, data leaving the cloud and old disks.
    - Docker image: a template. Container: a running copy. Data in a container is lost unless it is on a volume.
    - Terraform: `terraform init`, then `terraform plan` to see changes, then `terraform apply`. Keep state in shared, locked storage. `terraform destroy` deletes everything it manages.
    """, builtIn: true),
    Plugin(name: "networking", description: "IP, DNS, ports, TLS, subnets, troubleshooting", keywords: ["networking", "network", "dns", "tcp", "udp", "ip address", "subnet", "cidr", "port", "firewall", "router", "nat", "tls", "https", "vpn", "ping", "latency", "dhcp", "packet"], text: """
    - Opening a site: DNS turns the name into an IP address, TCP connects (SYN, SYN-ACK, ACK), TLS checks the certificate and encrypts, then HTTP asks for the page.
    - TCP is ordered and resends lost data (web, SSH). UDP does neither but is quicker (DNS, calls, games). HTTP/3 runs on UDP.
    - Ports: 22 SSH, 25 SMTP, 53 DNS, 67 and 68 DHCP, 80 HTTP, 443 HTTPS, 3306 MySQL, 3389 RDP, 5432 PostgreSQL, 5900 VNC and macOS Screen Sharing, 6379 Redis.
    - Private IPv4 ranges: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16. 127.0.0.1 is this computer.
    - CIDR: /n leaves 32-n bits, so 2^(32-n) addresses, minus 2 for network and broadcast. /24 has 256 (254 usable), /26 has 64 (62), /28 has 16 (14), /30 has 4 (2).
    - DNS records: A for IPv4, AAAA for IPv6, CNAME for another name, MX for mail, TXT for text, NS for name servers.
    - NAT lets many private addresses share one public address. A switch joins devices inside a network by MAC address; a router joins networks by IP address.
    - Check in order: link (`ifconfig`), gateway (`ping` the router), internet (`ping 1.1.1.1`), DNS (`dig example.com`), port (`nc -vz host 443`), web (`curl -v https://host`).
    - `ping 1.1.1.1` works but names fail: DNS problem. "Connection refused": the host answers but nothing listens there. A timeout: often a firewall or wrong address.
    - macOS: `lsof -nP -iTCP -sTCP:LISTEN` lists listening ports, `netstat -rn` shows routes, `traceroute host` shows the path.
    """, builtIn: true),
    Plugin(name: "remote-access", description: "SSH, screen sharing and safe remote access", keywords: ["ssh", "scp", "sftp", "remote", "remotely", "remote access", "remote login", "remote desktop", "screen sharing", "vnc", "rdp", "tmux", "tailscale"], text: """
    - Connect: `ssh user@host`. Another port: `ssh -p 2222 user@host`. Copy a file: `scp file user@host:path`. Sync a folder: `rsync -av folder/ user@host:folder/`.
    - Keys: `ssh-keygen -t ed25519`, then `ssh-copy-id user@host`. The .pub file is shared; the private key never leaves the computer and needs a passphrase.
    - Reach a private service through a tunnel: `ssh -L 5432:localhost:5432 user@host`, then connect to localhost:5432.
    - Keep work running after disconnecting: `tmux`, detach with Ctrl-B then D, return with `tmux attach`.
    - Mac, receiving side: System Settings, General, Sharing. Remote Login turns on SSH. Screen Sharing turns on viewing and control. Limit both to chosen users, and turn them off when not needed.
    - Connect to a Mac's screen: in Finder choose Go, Connect to Server, and enter `vnc://host`, or use the Screen Sharing app.
    - Windows uses Remote Desktop (RDP) on port 3389.
    - From outside the home network, use a VPN such as WireGuard or Tailscale. Do not open SSH, VNC or RDP to the internet with port forwarding.
    - Safer SSH server: keys only (`PasswordAuthentication no`), no root login (`PermitRootLogin no`), updates installed. Keep one session open while changing settings.
    - "Permission denied (publickey)": wrong user or key; look with `ssh -v`. A changed host key warning: find out why before removing the old key.
    - Only connect to computers you own or have permission to use.
    """, builtIn: true),
    // From Esri's documentation (ArcGIS Pro, REST API, Python API) and RFC 7946, read on
    // 2027-01-02. Nothing here was run in ArcGIS; docs/HANDOFF.md says what was tested.
    // Two plugins, because facts about maps got mixed into ArcPy scripts.
    Plugin(name: "gis", description: "ArcGIS, projections, GeoJSON, feature services, map formulas", keywords: ["gis", "arcgis", "esri", "geojson", "shapefile", "geodatabase", "geopackage", "qgis", "wkid", "epsg", "projection", "coordinate system", "utm", "mercator", "wgs 84", "wgs84", "nad83", "nad 1983", "haversine", "spatial join", "feature service", "exceededtransferlimit"], text: """
    These are general facts. Answer questions from them; do not search the project for them.
    - Define Projection only corrects the label of data whose coordinate system is unknown or wrong; coordinates stay. Project computes new coordinates in another system and writes a new dataset.
    - WKIDs: 4326 is WGS 84 in degrees, 3857 (old 102100) Web Mercator, 26901 to 26923 NAD 1983 UTM zones 1N to 23N, 32601 to 32660 WGS 84 UTM north.
    - Web Mercator enlarges areas far from the equator. Compare areas in an equal-area projection (Albers, Mollweide), measure distances locally in UTM or geodesically.
    - Spatial Join: JOIN_ONE_TO_ONE keeps one row per target, JOIN_ONE_TO_MANY makes a row for every match.
    - ArcPy comes only with ArcGIS Pro (Windows) or ArcGIS Server, not on a Mac. On a Mac: `pip install arcgis`, the ArcGIS API for Python, for web maps and services.
    - Esri JSON polygon: outer rings are clockwise, holes counterclockwise.
    - GeoJSON coordinates are [longitude, latitude], longitude first.
    - Feature service query: where, outFields, outSR, resultOffset, f=geojson. The response property exceededTransferLimit is true when there are more records. Page size says nothing. Loop:
      if not page.get("exceededTransferLimit"):
          return features
    - Esri JSON point to GeoJSON Feature:
      g = feature["geometry"]
      {"type": "Feature", "properties": feature["attributes"], "geometry": {"type": "Point", "coordinates": [g["x"], g["y"]]}}
    - Python formulas, in degrees. Each needs `import math` at the top of the file:
      zone = math.floor((lon + 180) / 6) + 1
      x = 6378137 * math.radians(lon)
      y = 6378137 * math.log(math.tan(math.pi / 4 + math.radians(lat) / 2))
      math.sin and math.cos need math.radians(degrees) first.
    """, builtIn: true),
    Plugin(name: "arcpy", description: "ArcPy scripts: projecting, buffers, joins, cursors", keywords: ["arcpy", "search cursor", "searchcursor", "update cursor", "updatecursor", "feature class"], text: """
    These are general facts. Answer questions from them; do not search the project for them. Use only the line that fits.
    - Every script starts with `import arcpy`. ArcPy comes only with ArcGIS Pro (Windows) or ArcGIS Server, not on a Mac, so a script can not be tested here.
    - Only to convert coordinates into another system, as a new dataset. DefineProjection just changes the label and converts nothing, so use Project in its place:
      arcpy.management.Project("in", "out", arcpy.SpatialReference(4326))
    - Buffer, directly on the data, without Project first. GEODESIC is right for large areas, PLANAR is the default:
      arcpy.analysis.Buffer("in", "out", "100 Meters", method="GEODESIC")
    - Join by location. JOIN_ONE_TO_MANY makes a row for every match:
      arcpy.analysis.SpatialJoin("targets", "joins", "out", "JOIN_ONE_TO_MANY", "KEEP_COMMON", match_option="WITHIN")
    - Read rows. List only the fields you need:
      with arcpy.da.SearchCursor("in", ["NAME"], "HEIGHT > 500") as cursor:
          for row in cursor:
              print(row[0])
    - Change rows. Nothing is saved without updateRow:
      with arcpy.da.UpdateCursor("in", ["A", "B"]) as cursor:
          for row in cursor:
              row[1] = row[0] * 2
              cursor.updateRow(row)
    - The field token SHAPE@XY gives only the x and y of a point. SHAPE@ gives the whole geometry and is slower.
    """, builtIn: true),
]

/// Whether a message asks for a general fact and nothing about the project. With the
/// fitting notes at hand, the model otherwise searched the project until time ran out.
/// Unsure means no. `files` are the project's files.
func asksForFact(_ request: String, files: [String]) -> Bool {
    let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.hasSuffix("?"), !text.contains(/^(?:please|(?:can|could|would|will) (?:you|we))\b/.ignoresCase()),
          !text.contains(/\b(?:this|these|our|we|here|do i|did i|i use|project|repo\w*|codebase|code|apps?|scripts?|folder|files?|config\w*|settings|tests?|functions?|class|variables?)\b/.ignoresCase()) else { return false }
    let words = Set(text.lowercased().split { !($0.isLetter || $0.isNumber || "._-".contains($0)) }.map(String.init))
    return !files.contains { file in
        let name = (file as NSString).lastPathComponent.lowercased(), stem = (name as NSString).deletingPathExtension
        return words.contains(name) || stem.count > 2 && words.contains(stem)
    }
}
