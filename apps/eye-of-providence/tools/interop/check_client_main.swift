import Foundation
// Connects with the real app's server check (SignedIlluminatiServer) and prints what happened.
setvbuf(stdout, nil, _IOLBF, 0)
let client = ModelHubClient(socketPath: { CommandLine.arguments[1] }, appName: "Eye of Providence",
                            tokenStore: ModelHubTokenStore(useRealKeychain: false), serverCheck: SignedIlluminatiServer())
switch client.connectNow(timeout: 10) {
case .success(let state): print("CLIENT connected \(state)")
case .failure(let e): print("CLIENT refused \(e.code): \(e.message)")
}
client.disconnect()
