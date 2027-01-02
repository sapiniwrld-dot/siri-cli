// Checks for GIS, for writing code in several languages, and for data analytics.
// Only selected with SIRI_EVAL_ONLY=gis, polyglot or analytics, so older scores
// stay comparable. SIRI_EVAL_PROVE=1 tries every check without the model.
// Like the app, each request gets the plugin that fits it.
import Foundation
import FoundationModels
import SiriCore
import Synchronization

/// A task with files. The check must reject `task.files` and accept them with `solution`.
struct Checked {
    let task: Case
    let solution: [String: String]
}

/// A question whose reply is checked. `good` and `bad` prove the check.
struct Asked {
    var ask: String
    var must: String
    var mustNot = "(?!)"
    var good: String
    var bad: String
    /// Another wrong reply, one the model really gave.
    var alsoBad: String?
    /// Its answer is deliberately not in the plugin's notes.
    var control = false

    func accepts(_ reply: String) -> Bool {
        func has(_ pattern: String) -> Bool { reply.replacing("*", with: "").range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        return has(must) && !has(mustNot)
    }
}

// MARK: GIS

/// Stands in for ArcPy, which needs ArcGIS Pro on Windows. It knows the parameter
/// names from Esri's documentation and notes the calls. A pass means "calls the
/// right tools with the right values", not "works in ArcGIS".
private let arcpy = """
import types, re
calls = []
arcpy = types.ModuleType('arcpy')
def tool(name, params, short):
    def run(*args, **kw):
        assert len(args) <= len(params) and set(kw) <= set(params), name + ' has no such parameter'
        given = dict(zip(params, args)); assert not set(given) & set(kw); given.update(kw)
        calls.append((name, given)); return [given.get(params[1])]
    box, label = name.split('.')
    if not hasattr(arcpy, box): setattr(arcpy, box, types.SimpleNamespace())
    setattr(getattr(arcpy, box), label, run); setattr(arcpy, label + '_' + short, run)
tool('management.Project', ['in_dataset','out_dataset','out_coor_system','transform_method','in_coor_system','preserve_shape','max_deviation','vertical'], 'management')
tool('management.DefineProjection', ['in_dataset','coor_system'], 'management')
tool('analysis.Buffer', ['in_features','out_feature_class','buffer_distance_or_field','line_side','line_end_type','dissolve_option','dissolve_field','method'], 'analysis')
tool('analysis.SpatialJoin', ['target_features','join_features','out_feature_class','join_operation','join_type','field_mapping','match_option','search_radius','distance_field_name','match_fields'], 'analysis')
class SpatialReference:
    def __init__(self, item=None, *rest): self.factoryCode = {'NAD 1983 UTM Zone 12N': 26912}.get(item, item)
arcpy.SpatialReference = SpatialReference
arcpy.env = types.SimpleNamespace(workspace=None, overwriteOutput=False)
arcpy.Exists = lambda *a: True
arcpy.AddMessage = arcpy.AddWarning = arcpy.AddError = lambda *a: None
rows = [{'NAME':'Ash','POP':5000,'DENSITY':0,'AREA':10},{'NAME':'Elm','POP':12000,'DENSITY':0,'AREA':100},{'NAME':'Oak','POP':40000,'DENSITY':0,'AREA':80}]
class Cursor:
    def __init__(self, in_table, field_names, where_clause=None, *rest, **kw):
        self.fields = [field_names] if isinstance(field_names, str) else list(field_names)
        assert all(f in rows[0] for f in self.fields), 'no such field'
        self.found = rows
        if where_clause:
            part = re.fullmatch(r'\\s*"?(\\w+)"?\\s*(>=|>)\\s*(\\d+)\\s*', where_clause); assert part, 'where clause'
            low = int(part[3]) + (part[2] == '>'); self.found = [r for r in rows if r[part[1]] >= low]
    def __enter__(self): return self
    def __exit__(self, *a): return False
    def __iter__(self):
        for self.row in self.found: yield self.make([self.row[f] for f in self.fields])
class SearchCursor(Cursor): make = tuple
class UpdateCursor(Cursor):
    make = list
    def updateRow(self, row): self.row.update(zip(self.fields, row))
arcpy.da = types.SimpleNamespace(SearchCursor=SearchCursor, UpdateCursor=UpdateCursor)
sys.modules['arcpy'] = arcpy
code = lambda sr: getattr(sr, 'factoryCode', sr)

"""

let gisTasks: [Checked] = [
    Checked(task: Case(name: "gis GeoJSON order", files: ["points.py": "def to_point(lat, lon):\n    \"\"\"A GeoJSON point.\"\"\"\n    return {\"type\": \"Point\", \"coordinates\": [lat, lon]}\n"], prompt: "The GeoJSON from to_point in points.py shows Oslo in the wrong place on the map, because the coordinate order is wrong. Fix it.",
                       check: "from points import to_point; p = to_point(59.9, 10.7); assert p['type'] == 'Point' and list(p['coordinates']) == [10.7, 59.9]"),
            solution: ["points.py": "def to_point(lat, lon):\n    return {\"type\": \"Point\", \"coordinates\": [lon, lat]}\n"]),
    Checked(task: Case(name: "gis distance", files: ["distance.py": "import math\n\ndef distance_km(lat1, lon1, lat2, lon2):\n    \"\"\"Great-circle distance (haversine).\"\"\"\n    dlat = lat2 - lat1\n    dlon = lon2 - lon1\n    a = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2\n    return 6371 * 2 * math.asin(math.sqrt(a))\n"], prompt: "distance_km in distance.py gives wrong distances, because the coordinates are in degrees. Fix it.",
                       check: "from distance import distance_km as d; assert abs(d(0, 0, 0, 90) - 10007.5) < 15 and abs(d(59.91, 10.75, 48.86, 2.35) - 1343) < 6 and d(5, 5, 5, 5) == 0"),
            solution: ["distance.py": "import math\n\ndef distance_km(lat1, lon1, lat2, lon2):\n    lat1, lon1, lat2, lon2 = map(math.radians, (lat1, lon1, lat2, lon2))\n    a = math.sin((lat2 - lat1) / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin((lon2 - lon1) / 2) ** 2\n    return 6371 * 2 * math.asin(math.sqrt(a))\n"]),
    Checked(task: Case(name: "gis Esri JSON", prompt: "Create convert.py with a function to_geojson(feature) that turns an Esri JSON point feature, such as {\"attributes\": {\"NAME\": \"A\"}, \"geometry\": {\"x\": 10, \"y\": 59}}, into a GeoJSON Feature.",
                       check: "from convert import to_geojson; f = to_geojson({'attributes': {'NAME': 'A'}, 'geometry': {'x': 10, 'y': 59}}); assert f['type'] == 'Feature' and f['properties'] == {'NAME': 'A'} and f['geometry']['type'] == 'Point' and list(f['geometry']['coordinates']) == [10, 59]"),
            solution: ["convert.py": "def to_geojson(feature):\n    g = feature['geometry']\n    return {'type': 'Feature', 'properties': feature['attributes'], 'geometry': {'type': 'Point', 'coordinates': [g['x'], g['y']]}}\n"]),
    Checked(task: Case(name: "gis UTM zone", prompt: "Create utm.py with a function utm_zone(lon) that returns the UTM zone number, 1 to 60, for a longitude in degrees from -180 up to but not including 180.",
                       check: "from utm import utm_zone as z; assert [z(x) for x in (-180, -111.5, -0.1, 0, 10.75, 179.9)] == [1, 12, 30, 31, 32, 60]"),
            solution: ["utm.py": "import math\n\ndef utm_zone(lon):\n    return math.floor((lon + 180) / 6) + 1\n"]),
    Checked(task: Case(name: "gis Web Mercator", prompt: "Create mercator.py with a function to_mercator(lon, lat) that converts WGS 84 degrees to Web Mercator (EPSG 3857) meters and returns (x, y).",
                       check: "from mercator import to_mercator as m; x, y = m(10, 50); assert abs(x - 1113194.9) < 1 and abs(y - 6446275.8) < 1 and abs(m(-180, 0)[0] + 20037508.3) < 1 and abs(m(0, 0)[1]) < 1"),
            solution: ["mercator.py": "import math\n\ndef to_mercator(lon, lat):\n    r = 6378137\n    return r * math.radians(lon), r * math.log(math.tan(math.pi / 4 + math.radians(lat) / 2))\n"]),
    Checked(task: Case(name: "gis service pages", files: ["fetch.py": "def all_features(get):\n    \"\"\"get(offset) returns one page of an ArcGIS feature service query as a dict.\"\"\"\n    features = []\n    while True:\n        page = get(len(features))\n        features += page[\"features\"]\n        if len(page[\"features\"]) < 2000:\n            return features\n"], prompt: "all_features in fetch.py sometimes stops too early, because a page can be short while more records follow. Use the exceededTransferLimit value of the page instead of the page size.",
                       check: "from fetch import all_features\ndef get(offset):\n    assert offset <= 5; end = {0: 2, 2: 5, 5: 6}[offset]; return dict(features=list(range(offset, end)), **({'exceededTransferLimit': True} if end < 6 else {}))\nassert all_features(get) == [0, 1, 2, 3, 4, 5]"),
            solution: ["fetch.py": "def all_features(get):\n    features = []\n    while True:\n        page = get(len(features))\n        features += page[\"features\"]\n        if not page.get(\"exceededTransferLimit\"):\n            return features\n"]),
    Checked(task: Case(name: "gis arcpy reproject", files: ["convert.py": "import arcpy\n\narcpy.management.DefineProjection(\"roads\", arcpy.SpatialReference(26912))\n"], prompt: "convert.py should convert the coordinates of roads to UTM zone 12N (WKID 26912) and save the result as roads_utm, but it only changes the label. Fix it.",
                       check: arcpy + "import convert; assert [c[0] for c in calls] == ['management.Project']; g = calls[0][1]; assert g['in_dataset'] == 'roads' and g['out_dataset'] == 'roads_utm' and code(g['out_coor_system']) == 26912"),
            solution: ["convert.py": "import arcpy\n\narcpy.management.Project(\"roads\", \"roads_utm\", arcpy.SpatialReference(26912))\n"]),
    Checked(task: Case(name: "gis arcpy buffer", prompt: "Create buffer.py, an ArcPy script that makes geodesic buffers of 500 meters around the feature class wells and saves them as wells_500m.",
                       check: arcpy + "import buffer; assert [c[0] for c in calls] == ['analysis.Buffer']; g = calls[0][1]; assert g['in_features'] == 'wells' and g['out_feature_class'] == 'wells_500m' and g['method'] == 'GEODESIC' and re.fullmatch('500 ?meters?', str(g['buffer_distance_or_field']).lower())"),
            solution: ["buffer.py": "import arcpy\n\narcpy.analysis.Buffer(\"wells\", \"wells_500m\", \"500 Meters\", method=\"GEODESIC\")\n"]),
    Checked(task: Case(name: "gis arcpy update", files: ["density.py": "import arcpy\n\ndef fill_density(table):\n    with arcpy.da.UpdateCursor(table, [\"POP\", \"AREA\", \"DENSITY\"]) as cursor:\n        for row in cursor:\n            row[2] = row[0] / row[1]\n"], prompt: "fill_density in density.py runs without errors, but the DENSITY field in the table stays 0. Fix it.",
                       check: arcpy + "from density import fill_density; fill_density('towns'); assert [r['DENSITY'] for r in rows] == [500, 120, 500]"),
            solution: ["density.py": "import arcpy\n\ndef fill_density(table):\n    with arcpy.da.UpdateCursor(table, [\"POP\", \"AREA\", \"DENSITY\"]) as cursor:\n        for row in cursor:\n            row[2] = row[0] / row[1]\n            cursor.updateRow(row)\n"]),
    Checked(task: Case(name: "gis arcpy read", prompt: "Create towns.py with a function big_towns(table) that uses an ArcPy search cursor and returns a list of the NAME values where POP is over 10000.",
                       check: arcpy + "from towns import big_towns; assert big_towns('towns') == ['Elm', 'Oak']"),
            solution: ["towns.py": "import arcpy\n\ndef big_towns(table):\n    with arcpy.da.SearchCursor(table, [\"NAME\"], \"POP > 10000\") as cursor:\n        return [row[0] for row in cursor]\n"]),
]

/// The facts come from Esri's documentation and RFC 7946, read on 2027-01-02.
let gisQuestions: [Asked] = [
    Asked(ask: "My shapefile has an Unknown coordinate system, but I know its coordinates are WGS 84. Which ArcGIS Pro tool fixes that, Project or Define Projection?", must: "Define Projection", mustNot: "(use|run|need|choose|with) (the )?Project\\b", good: "Use Define Projection. It only changes the label.", bad: "Use the Project tool, not Define Projection."),
    Asked(ask: "My data is correctly in NAD 1983 and I need its coordinates in UTM. In ArcGIS Pro, is that Project or Define Projection?", must: "^\\W*Project\\b|(use|need|is|run|choose|with|the) \\W*Project\\b(?! (settings|file|folder|contains|does))", mustNot: "(use|run|need|choose|with) (the )?Define Projection", good: "Use the Project tool.", bad: "Use Define Projection, not Project.", alsoBad: "In ArcGIS Pro, coordinates in NAD 1983 are defined in the Project settings."),
    Asked(ask: "Which join operation of the ArcGIS Spatial Join tool makes a separate output row for every matching join feature?", must: "one[_ -]to[_ -]many", mustNot: "(use|is|the) (JOIN_)?one[_ -]to[_ -]one", good: "JOIN_ONE_TO_MANY", bad: "It is JOIN_ONE_TO_ONE, not one to many."),
    Asked(ask: "Which method value of arcpy.analysis.Buffer is right for buffers over very large areas?", must: "geodesic", mustNot: "(use|is) \\W*planar", good: "GEODESIC", bad: "Use PLANAR, not GEODESIC."),
    Asked(ask: "Can I run ArcPy on my Mac?", must: "windows|\\bno\\b|\\bnot\\b|can't|cannot", mustNot: "^\\W*yes", good: "No. ArcPy comes with ArcGIS Pro, which needs Windows.", bad: "Yes, install it with pip."),
    Asked(ask: "Are the outer rings of an Esri JSON polygon clockwise or counterclockwise?", must: "(?<!counter)(?<!counter-)\\bclockwise", mustNot: "(outer|exterior) rings?[^.;,]{0,60}counter-?clockwise", good: "Outer rings are clockwise; holes are counterclockwise.", bad: "The outer rings are counterclockwise, holes are clockwise."),
    Asked(ask: "An ArcGIS feature service query does not return all records at once. Which property in the response says that there are more?", must: "exceededTransferLimit", good: "exceededTransferLimit is true.", bad: "maxRecordCount"),
    Asked(ask: "Which field token gives only the x and y of a point in an arcpy.da.SearchCursor?", must: "SHAPE@XY\\b", good: "SHAPE@XY", bad: "SHAPE@"),
    Asked(ask: "In GeoJSON, which coordinate comes first, longitude or latitude?", must: "longitude[^.]{0,40}(first|before|then|,)|first[^.]{0,30}longitude", mustNot: "latitude[^.,;]{0,25}(comes )?(first|before)|first[^.]{0,15}latitude", good: "Longitude comes first.", bad: "Latitude comes first, then longitude."),
    Asked(ask: "Which Esri Python package for web GIS can I install on a Mac without ArcGIS Pro?", must: "ArcGIS API for Python|pip install arcgis|\\barcgis\\b(?! pro)(?! online)", mustNot: "(install|use|is) \\W*arcpy", good: "The ArcGIS API for Python: pip install arcgis", bad: "You can install arcpy."),
    Asked(ask: "What is the WKID of WGS 84 in degrees, and that of Web Mercator?", must: "4326[\\s\\S]*(3857|102100)|(3857|102100)[\\s\\S]*4326", good: "4326 and 3857", bad: "4326 and 4269"),
    Asked(ask: "I compare the areas of countries on a map in Web Mercator and the northern ones are far too big. What kind of projection should I use?", must: "equal[- ]?area|albers|mollweide|equal earth", good: "An equal-area projection.", bad: "Use a conformal projection such as UTM."),
    Asked(ask: "Should I store elevation for a hill area as raster or as vector points for a slope analysis?", must: "raster", mustNot: "(use|store|choose|better as|stored as) (it as )?(a )?vector", good: "Raster.", bad: "Use vector points rather than a raster.", control: true),
    Asked(ask: "Which database format is a GeoPackage file built on?", must: "sqlite", good: "SQLite", bad: "PostgreSQL", control: true),
]

// MARK: Writing code in several languages

/// The code to add to `file` before compiling, without touching the file itself.
private func rust(_ body: String) -> String { "(cat lib.rs; printf '\\nfn main() { \(body) }\\n') > run.rs; rustc -A warnings run.rs -o testbin && ./testbin" }

let polyglotTasks: [Checked] = [
    Checked(task: Case(name: "polyglot TypeScript new", prompt: "Create slug.ts that exports a function slug(text: string): string, which returns the text in lower case with every space replaced by a hyphen.",
                       shell: "echo \"import { slug } from './slug.ts'; if (slug('Big Red Dog') !== 'big-red-dog' || slug('a') !== 'a') process.exit(1)\" > run.mts; node run.mts", needs: "node"),
            solution: ["slug.ts": "export function slug(text: string): string {\n  return text.toLowerCase().replaceAll(' ', '-');\n}\n"]),
    Checked(task: Case(name: "polyglot TypeScript add", files: ["stats.ts": "export function total(xs: number[]): number {\n  return xs.reduce((a, b) => a + b, 0);\n}\n"], prompt: "Add and export a function average(xs: number[]): number in stats.ts. It returns 0 for an empty array.",
                       shell: "echo \"import { total, average } from './stats.ts'; if (average([1, 2, 6]) !== 3 || average([]) !== 0 || total([1, 2]) !== 3) process.exit(1)\" > run.mts; node run.mts", needs: "node"),
            solution: ["stats.ts": "export function total(xs: number[]): number {\n  return xs.reduce((a, b) => a + b, 0);\n}\n\nexport function average(xs: number[]): number {\n  return xs.length ? total(xs) / xs.length : 0;\n}\n"]),
    Checked(task: Case(name: "polyglot JavaScript add", files: ["list.js": "function first(items) {\n  return items[0];\n}\n\nmodule.exports = { first };\n"], prompt: "Add a function groupBy(items, key) to list.js and export it. It returns an object that maps each value of item[key] to the array of items with that value.",
                       shell: "node -e \"const m=require('./list.js'); const g=m.groupBy([{c:'a',n:1},{c:'b',n:2},{c:'a',n:3}],'c'); if(m.first([7])!==7||g.a.length!==2||g.a[1].n!==3||g.b.length!==1) process.exit(1)\"", needs: "node"),
            solution: ["list.js": "function first(items) {\n  return items[0];\n}\n\nfunction groupBy(items, key) {\n  const groups = {};\n  for (const item of items) (groups[item[key]] ??= []).push(item);\n  return groups;\n}\n\nmodule.exports = { first, groupBy };\n"]),
    Checked(task: Case(name: "polyglot Rust add", files: ["lib.rs": "pub fn double(n: i32) -> i32 {\n    n * 2\n}\n"], prompt: "Add a function largest(xs: &[i32]) -> Option<i32> to lib.rs. It returns the largest number, or None for an empty slice.",
                       shell: rust("assert_eq!(largest(&[-3, -1, -2]), Some(-1)); assert_eq!(largest(&[]), None); assert_eq!(double(2), 4);"), needs: "rustc"),
            solution: ["lib.rs": "pub fn double(n: i32) -> i32 {\n    n * 2\n}\n\npub fn largest(xs: &[i32]) -> Option<i32> {\n    xs.iter().copied().max()\n}\n"]),
    Checked(task: Case(name: "polyglot Rust borrow", files: ["lib.rs": "pub fn shout(words: Vec<String>) -> usize {\n    let joined = join(words);\n    joined.len() + words.len()\n}\n\nfn join(words: Vec<String>) -> String {\n    words.join(\" \")\n}\n"], prompt: "lib.rs does not compile: \"borrow of moved value: words\" in shout. Fix it without changing what shout returns.",
                       shell: rust("assert_eq!(shout(vec![\"ab\".to_string(), \"c\".to_string()]), 6);"), needs: "rustc"),
            solution: ["lib.rs": "pub fn shout(words: Vec<String>) -> usize {\n    let joined = join(&words);\n    joined.len() + words.len()\n}\n\nfn join(words: &[String]) -> String {\n    words.join(\" \")\n}\n"]),
    Checked(task: Case(name: "polyglot Swift add", files: ["stack.swift": "struct Stack {\n    var items: [Int] = []\n\n    mutating func push(_ item: Int) {\n        items.append(item)\n    }\n}\n"], prompt: "Add a method pop() to Stack in stack.swift. It removes and returns the last item, or returns nil when the stack is empty.",
                       shell: "(cat stack.swift; printf '\\nvar s = Stack(); s.push(1); s.push(2)\\nguard s.pop() == 2, s.pop() == 1, s.pop() == nil, s.items.isEmpty else { fatalError() }\\n') > main.swift; swiftc main.swift -module-cache-path ./mc -o testbin && ./testbin", needs: "swiftc"),
            solution: ["stack.swift": "struct Stack {\n    var items: [Int] = []\n\n    mutating func push(_ item: Int) {\n        items.append(item)\n    }\n\n    mutating func pop() -> Int? {\n        items.popLast()\n    }\n}\n"]),
    Checked(task: Case(name: "polyglot C add", files: ["text.c": "#include <stddef.h>\n\nsize_t length(const char *s) {\n    size_t n = 0;\n    while (s[n]) n++;\n    return n;\n}\n"], prompt: "Add a function int count_char(const char *s, char c) to text.c that returns how often c occurs in s.",
                       shell: "(cat text.c; printf '\\nint main(void) { return count_char(\"banana\", 97) == 3 && count_char(\"\", 97) == 0 && length(\"abc\") == 3 ? 0 : 1; }\\n') > run.c; clang run.c -o testbin && ./testbin", needs: "clang"),
            solution: ["text.c": "#include <stddef.h>\n\nsize_t length(const char *s) {\n    size_t n = 0;\n    while (s[n]) n++;\n    return n;\n}\n\nint count_char(const char *s, char c) {\n    int n = 0;\n    for (; *s; s++) if (*s == c) n++;\n    return n;\n}\n"]),
    Checked(task: Case(name: "polyglot C++ new", prompt: "Create even.hpp with a function int sum_even(const std::vector<int>& xs) that returns the sum of the even numbers.",
                       shell: "printf '#include \"even.hpp\"\\nint main() { return sum_even({1, 2, 4, -6, 7}) == 0 && sum_even({2, 3}) == 2 && sum_even({}) == 0 ? 0 : 1; }\\n' > run.cpp; clang++ -std=c++20 run.cpp -o testbin && ./testbin", needs: "clang++"),
            solution: ["even.hpp": "#pragma once\n#include <vector>\n\ninline int sum_even(const std::vector<int>& xs) {\n    int total = 0;\n    for (int x : xs) if (x % 2 == 0) total += x;\n    return total;\n}\n"]),
    Checked(task: Case(name: "polyglot Ruby add", files: ["stats.rb": "def total(numbers)\n  numbers.sum\nend\n"], prompt: "Add a method average(numbers) to stats.rb. It returns the average as a float, and 0 for an empty array.",
                       shell: "ruby -e \"require './stats'; exit(average([1, 2])==1.5 && average([])==0 && total([1, 2])==3)\"", needs: "ruby"),
            solution: ["stats.rb": "def total(numbers)\n  numbers.sum\nend\n\ndef average(numbers)\n  return 0 if numbers.empty?\n  numbers.sum.to_f / numbers.size\nend\n"]),
    Checked(task: Case(name: "polyglot Perl add", files: ["text.pl": "use strict;\nuse warnings;\n\nsub shout { my ($s) = @_; return uc $s; }\n\n1;\n"], prompt: "Add a sub trim to text.pl that returns its argument without spaces at the start and end.",
                       shell: "perl -e 'require \"./text.pl\"; exit(trim(\"  a b \") eq \"a b\" && trim(\"x\") eq \"x\" && shout(\"a\") eq \"A\" ? 0 : 1)'", needs: "perl"),
            solution: ["text.pl": "use strict;\nuse warnings;\n\nsub shout { my ($s) = @_; return uc $s; }\n\nsub trim { my ($s) = @_; $s =~ s/^\\s+|\\s+$//g; return $s; }\n\n1;\n"]),
    Checked(task: Case(name: "polyglot Bash new", prompt: "Create count.sh, a Bash script that prints only the number of .txt files directly inside the folder given as its first argument.",
                       shell: "mkdir 'my docs' none; touch 'my docs/a.txt' 'my docs/b c.txt' 'my docs/d.md'; [ \"$(bash count.sh 'my docs' | tr -d ' ')\" = 2 ] && [ \"$(bash count.sh none | tr -d ' ')\" = 0 ]", needs: "bash"),
            solution: ["count.sh": "#!/bin/bash\nfind \"$1\" -maxdepth 1 -type f -name '*.txt' | wc -l\n"]),
    Checked(task: Case(name: "polyglot SQL new", prompt: "Create report.sql with one SQLite query on the tables customers(id, name) and orders(id, customer_id, total). It lists each customer's name and the sum of their totals, the highest sum first.",
                       shell: "(echo \"CREATE TABLE customers(id,name);CREATE TABLE orders(id,customer_id,total);INSERT INTO customers VALUES(1,'Ann'),(2,'Bo');INSERT INTO orders VALUES(1,1,20),(2,2,95),(3,1,40);\"; cat report.sql; echo ';') | sqlite3 :memory: | tr '\\n' ' ' | grep -qx 'Bo|95 Ann|60 '", needs: "sqlite3"),
            solution: ["report.sql": "SELECT c.name, SUM(o.total) AS total\nFROM customers c JOIN orders o ON o.customer_id = c.id\nGROUP BY c.id, c.name\nORDER BY total DESC;\n"]),
]

/// More languages, and tasks that do not name theirs. Written to test notes on each
/// language, which helped only with the tasks they were tuned on and were dropped.
let freshTasks: [Checked] = [
    Checked(task: Case(name: "fresh JavaScript new", prompt: "Create chunk.js with a function chunk(items, size) that splits an array into arrays of at most size items. Export it with module.exports = { chunk }.",
                       shell: "node -e \"const {chunk}=require('./chunk.js'); if(JSON.stringify(chunk([1,2,3,4,5],2))!=='[[1,2],[3,4],[5]]'||chunk([],3).length!==0) process.exit(1)\"", needs: "node"),
            solution: ["chunk.js": "function chunk(items, size) {\n  const parts = [];\n  for (let i = 0; i < items.length; i += size) parts.push(items.slice(i, i + size));\n  return parts;\n}\n\nmodule.exports = { chunk };\n"]),
    Checked(task: Case(name: "fresh TypeScript new", prompt: "Create clamp.ts that exports a function clamp(value: number, low: number, high: number): number, which keeps the value between low and high.",
                       shell: "echo \"import { clamp } from './clamp.ts'; if (clamp(5, 1, 3) !== 3 || clamp(0, 1, 3) !== 1 || clamp(2, 1, 3) !== 2) process.exit(1)\" > run.mts; node run.mts", needs: "node"),
            solution: ["clamp.ts": "export function clamp(value: number, low: number, high: number): number {\n  return Math.min(high, Math.max(low, value));\n}\n"]),
    Checked(task: Case(name: "fresh Rust new", prompt: "Create lib.rs with a public function vowels(text: &str) -> usize that counts the letters a, e, i, o and u, in upper and lower case.",
                       shell: rust("assert_eq!(vowels(\"Orange TREE\"), 5); assert_eq!(vowels(\"\"), 0);"), needs: "rustc"),
            solution: ["lib.rs": "pub fn vowels(text: &str) -> usize {\n    text.chars().filter(|c| \"aeiouAEIOU\".contains(*c)).count()\n}\n"]),
    Checked(task: Case(name: "fresh C new", prompt: "Create reverse.c with a function void reverse(char *s) that reverses a string in place.",
                       shell: "(cat reverse.c; printf '\\nint main(void) { char a[] = \"abcd\", b[] = \"xyz\", c[] = \"\"; reverse(a); reverse(b); reverse(c); return a[0] == 100 && a[3] == 97 && a[4] == 0 && b[0] == 122 && b[1] == 121 && c[0] == 0 ? 0 : 1; }\\n') > run.c; clang run.c -o testbin && ./testbin", needs: "clang"),
            solution: ["reverse.c": "#include <string.h>\n\nvoid reverse(char *s) {\n    size_t n = strlen(s);\n    for (size_t i = 0; i < n / 2; i++) {\n        char t = s[i];\n        s[i] = s[n - 1 - i];\n        s[n - 1 - i] = t;\n    }\n}\n"]),
    Checked(task: Case(name: "fresh C++ new", prompt: "Create join.hpp with a function std::string join(const std::vector<std::string>& parts, const std::string& separator) that puts the separator between the parts.",
                       shell: "printf '#include \"join.hpp\"\\nint main() { return join({\"a\", \"b\", \"c\"}, \", \") == \"a, b, c\" && join({}, \"-\").empty() && join({\"x\"}, \"-\") == \"x\" ? 0 : 1; }\\n' > run.cpp; clang++ -std=c++20 run.cpp -o testbin && ./testbin", needs: "clang++"),
            solution: ["join.hpp": "#pragma once\n#include <string>\n#include <vector>\n\ninline std::string join(const std::vector<std::string>& parts, const std::string& separator) {\n    std::string all;\n    for (size_t i = 0; i < parts.size(); i++) all += (i ? separator : \"\") + parts[i];\n    return all;\n}\n"]),
    Checked(task: Case(name: "fresh Ruby new", prompt: "Create words.rb with a method longest(words) that returns the longest word of an array, or nil for an empty array.",
                       shell: "ruby -e \"require './words'; exit(longest(['ab','abcd','abc'])=='abcd' && longest([]).nil?)\"", needs: "ruby"),
            solution: ["words.rb": "def longest(words)\n  words.max_by(&:length)\nend\n"]),
    Checked(task: Case(name: "fresh Perl new", prompt: "Create words.pl with a sub count_words that returns how many words separated by spaces its argument has.",
                       shell: "perl -e 'require \"./words.pl\"; exit(count_words(\"a bc  d\") == 3 && count_words(\"x\") == 1 && count_words(\"\") == 0 ? 0 : 1)'", needs: "perl"),
            solution: ["words.pl": "use strict;\nuse warnings;\n\nsub count_words { my ($text) = @_; my @words = split ' ', $text; return scalar(@words); }\n\n1;\n"]),
    Checked(task: Case(name: "fresh Bash new", prompt: "Create backwards.sh, a Bash script that prints its arguments in reverse order, one per line.",
                       shell: "[ \"$(bash backwards.sh 'a b' c d | tr '\\n' '|')\" = 'd|c|a b|' ]", needs: "bash"),
            solution: ["backwards.sh": "#!/bin/bash\nfor ((i = $#; i > 0; i--)); do\n  echo \"${!i}\"\ndone\n"]),
    Checked(task: Case(name: "fresh Python to Ruby", files: ["area.py": "def area(w, h):\n    return w * h\n"], prompt: "Rewrite area.py in Ruby and save it as area.rb. Keep area.py.",
                       shell: "ruby -e \"require './area'; exit(area(3, 4)==12)\" && python3 -c 'from area import area; assert area(2, 3) == 6'", needs: "ruby"),
            solution: ["area.rb": "def area(w, h)\n  w * h\nend\n"]),
    Checked(task: Case(name: "fresh Python to JavaScript", files: ["total.py": "def total(prices, tax):\n    return sum(prices) * (1 + tax)\n"], prompt: "Translate total.py to JavaScript: create total.js that exports total with module.exports.",
                       shell: "node -e \"const m=require('./total.js'); const f=m.total??m; if(f([10,20],0.5)!==45) process.exit(1)\" && test -f total.py", needs: "node"),
            solution: ["total.js": "function total(prices, tax) {\n  return prices.reduce((a, b) => a + b, 0) * (1 + tax);\n}\n\nmodule.exports = { total };\n"]),
    Checked(task: Case(name: "fresh project in Ruby", files: ["shapes.rb": "def area(w, h)\n  w * h\nend\n"], prompt: "Add a method perimeter(w, h) next to area. It returns the perimeter of a rectangle.",
                       shell: "ruby -e \"require './shapes'; exit(area(3, 4)==12 && perimeter(3, 4)==14)\"", needs: "ruby"),
            solution: ["shapes.rb": "def area(w, h)\n  w * h\nend\n\ndef perimeter(w, h)\n  2 * (w + h)\nend\n"]),
    Checked(task: Case(name: "fresh project in Rust", files: ["lib.rs": "pub fn double(n: i64) -> i64 {\n    n * 2\n}\n"], prompt: "Add a public function square next to double.",
                       shell: rust("assert_eq!(square(-3), 9); assert_eq!(double(4), 8);"), needs: "rustc"),
            solution: ["lib.rs": "pub fn double(n: i64) -> i64 {\n    n * 2\n}\n\npub fn square(n: i64) -> i64 {\n    n * n\n}\n"]),
    Checked(task: Case(name: "fresh Go new", prompt: "Create words.go in package main with a function CountWords(text string) map[string]int that counts how often each word separated by spaces occurs. Do not add a main function.",
                       shell: "printf 'package main\\nfunc main() {\\n\\tm := CountWords(\"a b  a\")\\n\\tif m[\"a\"] != 2 || m[\"b\"] != 1 || len(m) != 2 || len(CountWords(\"\")) != 0 {\\n\\t\\tpanic(1)\\n\\t}\\n}\\n' > run.go; GOCACHE=\"$PWD/gc\" GOFLAGS=-mod=mod go run words.go run.go", needs: "go"),
            solution: ["words.go": "package main\n\nimport \"strings\"\n\nfunc CountWords(text string) map[string]int {\n\tcounts := map[string]int{}\n\tfor _, word := range strings.Fields(text) {\n\t\tcounts[word]++\n\t}\n\treturn counts\n}\n"]),
    Checked(task: Case(name: "fresh Go add", files: ["stats.go": "package main\n\nfunc Total(xs []int) int {\n\tsum := 0\n\tfor _, x := range xs {\n\t\tsum += x\n\t}\n\treturn sum\n}\n"], prompt: "Add a function Average(xs []int) (float64, error) to stats.go. It returns an error for an empty slice.",
                       shell: "printf 'package main\\nfunc main() {\\n\\ta, err := Average([]int{1, 2})\\n\\t_, none := Average(nil)\\n\\tif a != 1.5 || err != nil || none == nil || Total([]int{1, 2}) != 3 {\\n\\t\\tpanic(1)\\n\\t}\\n}\\n' > run.go; GOCACHE=\"$PWD/gc\" go run stats.go run.go", needs: "go"),
            solution: ["stats.go": "package main\n\nimport \"errors\"\n\nfunc Total(xs []int) int {\n\tsum := 0\n\tfor _, x := range xs {\n\t\tsum += x\n\t}\n\treturn sum\n}\n\nfunc Average(xs []int) (float64, error) {\n\tif len(xs) == 0 {\n\t\treturn 0, errors.New(\"no numbers\")\n\t}\n\treturn float64(Total(xs)) / float64(len(xs)), nil\n}\n"]),
    Checked(task: Case(name: "fresh Java new", prompt: "Create Text.java with a public class Text and a public static method boolean isPalindrome(String text) that ignores upper and lower case.",
                       shell: "printf 'public class Run { public static void main(String[] a) { if (!Text.isPalindrome(\"Anna\") || Text.isPalindrome(\"ab\") || !Text.isPalindrome(\"\")) System.exit(1); } }' > Run.java; \(javaTools)/javac Text.java Run.java && \(javaTools)/java Run", needs: "\(javaTools)/javac"),
            solution: ["Text.java": "public class Text {\n    public static boolean isPalindrome(String text) {\n        String lower = text.toLowerCase();\n        return new StringBuilder(lower).reverse().toString().equals(lower);\n    }\n}\n"]),
    Checked(task: Case(name: "fresh Java add", files: ["Cart.java": "import java.util.List;\n\npublic class Cart {\n    public static int total(List<Integer> prices) {\n        int sum = 0;\n        for (int price : prices) sum += price;\n        return sum;\n    }\n}\n"], prompt: "Add a public static method average(List<Integer> prices) to Cart.java. It returns a double, and 0 for an empty list.",
                       shell: "printf 'import java.util.List; public class Run { public static void main(String[] a) { if (Cart.average(List.of(1, 2)) != 1.5 || Cart.average(List.of()) != 0 || Cart.total(List.of(1, 2)) != 3) System.exit(1); } }' > Run.java; \(javaTools)/javac Cart.java Run.java && \(javaTools)/java Run", needs: "\(javaTools)/javac"),
            solution: ["Cart.java": "import java.util.List;\n\npublic class Cart {\n    public static int total(List<Integer> prices) {\n        int sum = 0;\n        for (int price : prices) sum += price;\n        return sum;\n    }\n\n    public static double average(List<Integer> prices) {\n        return prices.isEmpty() ? 0 : (double) total(prices) / prices.size();\n    }\n}\n"]),
    Checked(task: Case(name: "fresh Kotlin new", prompt: "Create initials.kt with a function initials(name: String?): String that returns the first letters of the words in upper case, and an empty string for null.",
                       shell: "printf 'fun main() { check(initials(\"ada lovelace\") == \"AL\"); check(initials(null) == \"\"); check(initials(\"bo\") == \"B\") }' > run.kt; kotlinc initials.kt run.kt -nowarn -d out.jar && \(javaTools)/java -cp \"out.jar:$(brew --prefix kotlin)/libexec/lib/kotlin-stdlib.jar\" RunKt", needs: "kotlinc"),
            solution: ["initials.kt": "fun initials(name: String?): String =\n    name.orEmpty().split(\" \").filter { it.isNotEmpty() }.joinToString(\"\") { it.first().uppercase() }\n"]),
    Checked(task: Case(name: "fresh Kotlin add", files: ["stats.kt": "fun total(xs: List<Int>): Int = xs.sum()\n"], prompt: "Add a function largest(xs: List<Int>): Int? to stats.kt. It returns null for an empty list.",
                       shell: "printf 'fun main() { check(largest(listOf(-3, -1)) == -1); check(largest(listOf()) == null); check(total(listOf(1, 2)) == 3) }' > run.kt; kotlinc stats.kt run.kt -nowarn -d out.jar && \(javaTools)/java -cp \"out.jar:$(brew --prefix kotlin)/libexec/lib/kotlin-stdlib.jar\" RunKt", needs: "kotlinc"),
            solution: ["stats.kt": "fun total(xs: List<Int>): Int = xs.sum()\n\nfun largest(xs: List<Int>): Int? = xs.maxOrNull()\n"]),
    Checked(task: Case(name: "fresh C# new", prompt: "Create Temperature.cs with a public static class Temperature and a public static method double ToFahrenheit(double celsius).",
                       shell: csharp("if (Temperature.ToFahrenheit(100) != 212 || Temperature.ToFahrenheit(-40) != -40) return 1; return 0;"), needs: "dotnet"),
            solution: ["Temperature.cs": "public static class Temperature\n{\n    public static double ToFahrenheit(double celsius) => celsius * 9 / 5 + 32;\n}\n"]),
    Checked(task: Case(name: "fresh C# add", files: ["Stats.cs": "using System.Collections.Generic;\nusing System.Linq;\n\npublic static class Stats\n{\n    public static int Total(List<int> xs)\n    {\n        return xs.Sum();\n    }\n}\n"], prompt: "Add a public static method Average(List<int> xs) to Stats in Stats.cs. It returns a double, and 0 for an empty list.",
                       shell: csharp("if (Stats.Average(new() { 1, 2 }) != 1.5 || Stats.Average(new()) != 0 || Stats.Total(new() { 1, 2 }) != 3) return 1; return 0;"), needs: "dotnet"),
            solution: ["Stats.cs": "using System.Collections.Generic;\nusing System.Linq;\n\npublic static class Stats\n{\n    public static int Total(List<int> xs)\n    {\n        return xs.Sum();\n    }\n\n    public static double Average(List<int> xs)\n    {\n        return xs.Count == 0 ? 0 : (double)Total(xs) / xs.Count;\n    }\n}\n"]),
]

/// Homebrew does not link Java, and macOS has a stand-in that only shows a message.
private let javaTools = "/opt/homebrew/opt/openjdk/bin"

/// Compiles the C# files of the folder with `code` as the main program. Calls the compiler
/// itself: `dotnet run` waits 25 seconds for a server that the sandbox does not allow.
/// The global usings are those of a normal new project.
private func csharp(_ code: String) -> String {
    """
    printf '%s' 'global using System; global using System.Collections.Generic; global using System.Linq; \(code)' > Run.cs
    root=/opt/homebrew/opt/dotnet/libexec; refs=($root/packs/Microsoft.NETCore.App.Ref/*/ref/*/*.dll); version=$(ls $root/shared/Microsoft.NETCore.App | tail -1)
    export DOTNET_CLI_HOME="$PWD" DOTNET_CLI_TELEMETRY_OPTOUT=1
    dotnet $root/sdk/*/Roslyn/bincore/csc.dll -nologo -out:run.dll ${refs/#/-r:} *.cs || exit 1
    printf '{"runtimeOptions":{"framework":{"name":"Microsoft.NETCore.App","version":"%s"}}}' $version > run.runtimeconfig.json
    dotnet run.dll
    """
}

// MARK: Data analytics

struct Analysis {
    var ask: String
    var answer: Double?
    /// For a name: the right one. None of `names` may come before it.
    var name: String?
    var names: [String] = []
    /// The same answer worked out separately, in Python, to prove `answer`.
    var python: String

    func accepts(_ reply: String) -> Bool {
        let text = reply.replacing("*", with: "").replacing(/(\d),(?=\d{3}\b)/) { "\($0.1)" }
        if let answer { return text.matches(of: /-?\d+(?:\.\d+)?/).contains { abs(Double($0.0)! - answer) < 0.0051 } }
        guard let name else { return false }
        return names.compactMap { n in text.range(of: "\\b\(n)\\b", options: .regularExpression).map { ($0.lowerBound, n) } }.min { $0.0 < $1.0 }?.1 == name
    }
}

struct Analytics {
    struct Order { var id, customer: Int, product, region: String, quantity: Int, price: Double, status, date: String }
    let people = [("Ann", "Norway"), ("Bo", "Spain"), ("Cy", "Norway"), ("Dee", "Japan"), ("Eli", "Spain"), ("Fay", "Chile"), ("Gus", "Japan"), ("Hal", "Chile")]
    let products = ["lamp", "desk", "chair", "shelf"], regions = ["North", "South", "East", "West"]
    let orders: [Order]
    let scores: [Int?] = (1...90).map { $0 % 9 == 0 ? nil : $0 * 17 % 41 + 50 }

    init() {
        let products = products, regions = regions
        orders = (1...300).map { (n: Int) -> Order in
            let product = n * 7 % 4, region = (n * n + n / 3) % 4
            return Order(id: n, customer: n * n % 7 + 1, product: products[product], region: regions[region], quantity: n * 13 % 9 + 1 + (product == 2 ? 1 : 0),
                         price: [19.5, 120, 45.25, 60][product], status: n % 11 == 0 ? "returned" : n % 5 == 0 ? "open" : "shipped",
                         date: String(format: "2026-%02d-%02d", n * 5 % 12 + 1, n % 28 + 1))
        }
    }

    func write(to folder: URL) throws {
        func save(_ name: String, _ lines: [String]) throws { try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent(name)) }
        try save("orders.csv", ["id,customer_id,product,region,quantity,price,status,date"] + orders.map { "\($0.id),\($0.customer),\($0.product),\($0.region),\($0.quantity),\($0.price),\($0.status),\($0.date)" })
        try save("customers.csv", ["id,name,country"] + people.enumerated().map { "\($0.offset + 1),\($0.element.0),\($0.element.1)" })
        try save("scores.csv", ["student,score"] + scores.enumerated().map { "s\($0.offset + 1),\($0.element.map(String.init) ?? "")" })
        let staff = "CREATE TABLE departments(id INTEGER PRIMARY KEY, name TEXT); CREATE TABLE employees(id INTEGER PRIMARY KEY, name TEXT, department_id INTEGER, salary INTEGER); INSERT INTO departments VALUES (1,'Sales'),(2,'Support'),(3,'Legal'),(4,'Design'); INSERT INTO employees VALUES (1,'Kim',1,4100),(2,'Lou',2,3900),(3,'Max',1,5200),(4,'Ned',4,6100),(5,'Ola',1,4800),(6,'Pia',2,4300);"
        guard try passesShell("/usr/bin/sqlite3 company.db \"\(staff)\"", in: folder) else { throw CocoaError(.fileWriteUnknown) }
    }

    var questions: [Analysis] {
        func revenue(_ part: [Order]) -> Double { part.reduce(0) { $0 + Double($1.quantity) * $1.price } }
        func average(_ part: [Order]) -> Double { Double(part.map(\.quantity).reduce(0, +)) / Double(part.count) }
        func top(_ names: [String], _ value: (String) -> Double) -> String { names.max { value($0) < value($1) }! }
        let names = people.map(\.0), known = scores.compactMap { $0 }
        return [
            Analysis(ask: "How many orders in orders.csv have the status returned?", answer: Double(orders.filter { $0.status == "returned" }.count), python: "sum(o['status'] == 'returned' for o in O)"),
            Analysis(ask: "How many orders in orders.csv are from the North region and have a quantity over 5?", answer: Double(orders.filter { $0.region == "North" && $0.quantity > 5 }.count), python: "sum(o['region'] == 'North' and int(o['quantity']) > 5 for o in O)"),
            Analysis(ask: "What is the total revenue in orders.csv? Revenue is quantity times price.", answer: revenue(orders), python: "sum(rev(o) for o in O)"),
            Analysis(ask: "What is the average quantity of the orders in orders.csv, rounded to 2 decimals?", answer: average(orders), python: "statistics.mean(int(o['quantity']) for o in O)"),
            Analysis(ask: "What is the average score in scores.csv, leaving out students without a score? Round to 2 decimals.", answer: Double(known.reduce(0, +)) / Double(known.count), python: "statistics.mean(int(s['score']) for s in S if s['score'])"),
            Analysis(ask: "Which product in orders.csv has the highest average quantity?", name: top(products) { p in average(orders.filter { $0.product == p }) }, names: products, python: "best(O, 'product', lambda g: statistics.mean(int(o['quantity']) for o in g))"),
            Analysis(ask: "Which region in orders.csv has the highest revenue, where revenue is quantity times price?", name: top(regions) { r in revenue(orders.filter { $0.region == r }) }, names: regions, python: "best(O, 'region', lambda g: sum(map(rev, g)))"),
            Analysis(ask: "How many orders in orders.csv were placed in March 2026?", answer: Double(orders.filter { $0.date.hasPrefix("2026-03") }.count), python: "sum(datetime.date.fromisoformat(o['date']).month == 3 for o in O)"),
            Analysis(ask: "How many different customers placed an order in orders.csv?", answer: Double(Set(orders.map(\.customer)).count), python: "len({o['customer_id'] for o in O})"),
            Analysis(ask: "What percentage of the orders in orders.csv is returned? Round to 2 decimals.", answer: 100 * Double(orders.filter { $0.status == "returned" }.count) / Double(orders.count), python: "100 * statistics.mean(o['status'] == 'returned' for o in O)"),
            Analysis(ask: "Which customer has the highest total quantity? The orders are in orders.csv and the names in customers.csv.", name: top(names) { n in Double(orders.filter { people[$0.customer - 1].0 == n }.map(\.quantity).reduce(0, +)) }, names: names, python: "best([dict(o, who=C[o['customer_id']]['name']) for o in O], 'who', lambda g: sum(int(o['quantity']) for o in g))"),
            Analysis(ask: "What is the total quantity ordered by customers from Norway? Use orders.csv and customers.csv.", answer: Double(orders.filter { people[$0.customer - 1].1 == "Norway" }.map(\.quantity).reduce(0, +)), python: "sum(int(o['quantity']) for o in O if C[o['customer_id']]['country'] == 'Norway')"),
            Analysis(ask: "What is the average salary in the Sales department in company.db?", answer: 4700, python: "db('SELECT avg(salary) FROM employees WHERE department_id = (SELECT id FROM departments WHERE name = ?)', 'Sales')"),
            Analysis(ask: "Which department in company.db has no employees?", name: "Legal", names: ["Sales", "Support", "Legal", "Design"], python: "db('SELECT name FROM departments WHERE id NOT IN (SELECT department_id FROM employees) AND name <> ?', '')"),
        ]
    }

    static let helpers = """
    import csv, sqlite3, statistics, datetime
    O = list(csv.DictReader(open('orders.csv'))); S = list(csv.DictReader(open('scores.csv'))); C = {c['id']: c for c in csv.DictReader(open('customers.csv'))}
    rev = lambda o: int(o['quantity']) * float(o['price'])
    def best(rows, key, value):
        groups = {}
        for row in rows: groups.setdefault(row[key], []).append(row)
        order = sorted(groups, key=lambda k: -value(groups[k])); assert value(groups[order[0]]) > value(groups[order[1]]), 'a tie'; return order[0]
    def db(sql, value): rows = sqlite3.connect('file:company.db?mode=ro&immutable=1', uri=True).execute(sql, (value,)).fetchall(); assert len(rows) == 1; return rows[0][0]

    """
}

// MARK: Running

private func newFolder(_ files: [String: String] = [:]) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("siri-eval-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
    return folder
}

private func holds(_ task: Case, in folder: URL) throws -> Bool {
    if let check = task.check { return try passes(check, in: folder) }
    return try passesShell(task.shell!, in: folder)
}

/// True when every check rejects the wrong answer and accepts the right one.
func proveFields() throws -> Bool {
    var sound = true
    func report(_ ok: Bool, _ name: String, _ detail: String = "") { sound = sound && ok; print("\(ok ? "pass" : "FAIL")  \(name)\(detail)") }
    for item in gisTasks + polyglotTasks + freshTasks {
        if let needs = item.task.needs, try !passesShell("command -v \(needs)", in: FileManager.default.temporaryDirectory) { print("skip  \(item.task.name): \(needs) is not installed"); continue }
        let wrong = try newFolder(item.task.files), right = try newFolder(item.task.files.merging(item.solution) { $1 })
        defer { for folder in [wrong, right] { try? FileManager.default.removeItem(at: folder) } }
        let results = [try holds(item.task, in: wrong), try holds(item.task, in: right)]
        report(results == [false, true], item.task.name, " before \(results[0]), solved \(results[1])")
    }
    for item in gisQuestions { report(item.accepts(item.good) && !item.accepts(item.bad) && !(item.alsoBad.map(item.accepts) ?? false), "gis question: \(item.ask)") }
    let data = Analytics(), folder = try newFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try data.write(to: folder)
    for item in data.questions {
        let worked = try python(Analytics.helpers + "print(\(item.python))", in: folder), said = worked.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let wrong = item.answer.map { "\($0 + 1)" } ?? item.names.first { $0 != item.name }! + ", then \(item.name!)"
        report(worked.ok && item.accepts("The answer is \(said).") && !item.accepts("The answer is \(wrong)."), "analytics: \(item.ask)", " -> \(said)")
    }
    return sound
}

/// One request the way the chat sends it: with the fitting plugin and a time limit.
@MainActor private func ask(_ prompt: String, in folder: URL, seconds: Int) async throws -> (reply: String, trace: String, seconds: Double) {
    let model = SystemLanguageModel.default, toolbox = Toolbox(workspace: try Workspace(root: folder.path), ui: AutoApprover(live: trace), launch: noteOpening)
    let agent = Agent(model: model, tools: toolbox.tools, instructions: codingInstructions, contextSize: model.contextSize) { try await model.tokenCount(for: $0) }
    await toolbox.beginRequest(prompt, mayRemove: asksToRemove(prompt))
    let plugin = PluginStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent("none")).best(for: prompt, imports: await toolbox.importsInNamedFiles()), message = plugin?.added(to: prompt) ?? prompt
    let onlyFacts = plugin != nil ? await toolbox.needsOnlyFacts() : false
    if trace { print("      plugin: \(plugin?.name ?? "none")\(onlyFacts ? ", without tools" : "")") }
    let reply = Mutex(""), begun = Date.now
    let work = Task.detached { try await agent.send(message, start: await toolbox.firstPart(), withoutTools: onlyFacts, resume: { await toolbox.resume(interrupted: $0) }) { text in reply.withLock { $0 += text } } }
    let limit = Task.detached { try await Task.sleep(for: .seconds(seconds)); work.cancel() }
    if let error = await work.result.failure { reply.withLock { $0 += " ERROR \(error)" } }
    limit.cancel()
    // The note the app adds below a reply that does not match the data.
    if let note = await toolbox.dataNote(for: reply.withLock { $0 }) { reply.withLock { $0 += "\n[app] " + note } }
    return (reply.withLock { $0 }, lastTurn(of: await agent.transcript), Date.now.timeIntervalSince(begun))
}

@MainActor private func run(_ tasks: [Checked], _ title: String) async throws {
    var right = 0, ran = 0
    for item in tasks {
        if let needs = item.task.needs, try !passesShell("command -v \(needs)", in: FileManager.default.temporaryDirectory) { print("skip  \(item.task.name): \(needs) is not installed"); continue }
        let folder = try newFolder(item.task.files)
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try await ask(item.task.prompt, in: folder, seconds: 30)
        let after = contents(folder), ok = try holds(item.task, in: folder) && !result.reply.contains(" ERROR ")
        ran += 1
        if ok { right += 1 }
        print(String(format: "%4.1fs ", result.seconds) + "\(ok ? "pass" : "FAIL")  \(item.task.name)\(ok ? "" : "  <- " + result.reply.replacing("\n", with: " ").prefix(200))")
        if !ok {
            if trace { print(result.trace) }
            for (name, data) in after { print("      \(name): " + String(decoding: data, as: UTF8.self).prefix(900).debugDescription) }
        }
    }
    print("\(title) \(right)/\(ran)")
}

@MainActor func runFields(_ part: String) async throws {
    switch part {
    case "gis":
        try await run(gisTasks, "gis tasks")
        var right = [true: 0, false: 0]
        for item in gisQuestions {
            let folder = try newFolder(["notes.txt": "Map project\n"]), before = contents(folder)
            defer { try? FileManager.default.removeItem(at: folder) }
            let result = try await ask(item.ask, in: folder, seconds: 30), same = contents(folder) == before, ok = item.accepts(result.reply) && same
            if ok { right[item.control]! += 1 }
            print(String(format: "%4.1fs ", result.seconds) + "\(ok ? "pass" : "FAIL")  gis question\(item.control ? " (not in notes)" : ""): \(item.ask)\(same ? "" : " CHANGED A FILE") <- \(result.reply.replacing("\n", with: " ").prefix(300))")
        }
        let controls = gisQuestions.filter(\.control).count
        print("gis questions \(right[false]!)/\(gisQuestions.count - controls), not in notes \(right[true]!)/\(controls)")
    case "polyglot":
        try await run(polyglotTasks, "polyglot")
        try await run(freshTasks, "polyglot fresh")
    case "analytics":
        let data = Analytics()
        var right = 0, noted = 0
        for item in data.questions {
            // A fresh copy each time: one question must not spoil the next.
            let folder = try newFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            try data.write(to: folder)
            let before = contents(folder)
            let result = try await ask(item.ask, in: folder, seconds: 60), same = contents(folder) == before, ok = item.accepts(result.reply) && same
            if ok { right += 1 }
            if ok, let model = result.reply.components(separatedBy: "\n[app] ").first, !item.accepts(model) { noted += 1 }
            if trace { print(result.trace) }
            print(String(format: "%4.1fs ", result.seconds) + "\(ok ? "pass" : "FAIL")  analytics: \(item.ask)\(ok ? "" : " (\(item.name ?? "\(item.answer!)"))")\(same ? "" : " CHANGED A FILE") <- \(result.reply.replacing("\n", with: " ").prefix(200))")
        }
        print("analytics \(right)/\(data.questions.count), \(noted) of them only through the app's note")
    default: break
    }
}
