import Foundation
nonisolated extension FixtureProtocol {
    static var uploads = 0
    static var targets = [String:String]()
    func emulateBackup(_ url: URL) -> Bool {
        func send(_ object: [String:Any], _ code: Int = 200) {
            let bytes = try! JSONSerialization.data(withJSONObject:object)
            let response = HTTPURLResponse(url:url,statusCode:code,httpVersion:"HTTP/1.1",headerFields:nil)!
            client!.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client!.urlProtocol(self,didLoad:bytes)
            client!.urlProtocolDidFinishLoading(self)
        }
        if url.host == "storage.yandex.net",request.httpMethod == "PUT" {
            precondition(request.value(forHTTPHeaderField:"Authorization") == nil)
            let path = Self.targets[url.lastPathComponent]!
            precondition(Self.files[path] == nil)
            var bytes = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer {stream.close()}
                var buffer = [UInt8](repeating:0,count:8192)
                while true {
                    let n = stream.read(&buffer,maxLength:buffer.count)
                    if n <= 0 { break }
                    bytes.append(contentsOf:buffer.prefix(n))
                }
            }
            if bytes.isEmpty { print("No request stream");send([:],400); return true }
            Self.files[path] = bytes
            Self.uploads += 1
            send([:],201)
            return true
        }
        guard url.host == "cloud-api.yandex.net" else {return false}
        precondition(request.value(forHTTPHeaderField:"Authorization") == "OAuth mock")
        if url.path == "/v1/disk" { send(["total_space":9000000000,"used_space":0]);return true }
        let query = URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!
        let path = query.first { $0.name == "path" }!.value!
        guard path.hasPrefix("disk:/SixTest") else { return false }
        if request.httpMethod == "PUT" {send([:],201);return true}
        if url.path.hasSuffix("/upload") {
            precondition(query.contains { $0.name == "overwrite" && $0.value == "false" })
            let key = sha(Data(path.utf8))
            Self.targets[key] = path
            send(["href":"https://storage.yandex.net/"+key,"method":"PUT"])
            return true
        }
        guard let fields = query.first(where: { $0.name == "fields" })?.value else {return false}
        if fields == "type" { send(["type":"dir"]);return true }
        if fields == "type,size,sha256,md5" {
            if let data = Self.files[path] {send(["type":"file","size":data.count,"sha256":sha(data)])}
            else {send([:],404)}
            return true
        }
        return false
    }
}
