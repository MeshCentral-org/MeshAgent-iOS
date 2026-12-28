import SwiftUI

// Shows a sign-in request with Approve and Deny.
struct AuthView: View {
    @EnvironmentObject var appState: AppState
    @State private var isProcessing = false
    
    var body: some View {
        VStack(spacing: 30) {
            Spacer()
            
            Image(systemName: "lock.shield.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 100, height: 100)
                .foregroundColor(.blue)
            
            Text("Two-Factor Authentication")
                .font(.title)
                .fontWeight(.bold)
            
            if let url = appState.auth2FAUrl {
                Text("Authentication request received")
                    .font(.headline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                
                if let username = extractUsername(from: url) {
                    Text("User: \(username)")
                        .font(.subheadline)
                        .padding()
                        .background(Color.gray.opacity(0.1))
                        .cornerRadius(8)
                }
                
                Spacer()
                
                if !isProcessing {
                    VStack(spacing: 16) {
                        Button(action: {
                            handleApproval(approved: true, url: url)
                        }) {
                            HStack {
                                Image(systemName: "checkmark.circle.fill")
                                Text("Approve")
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.green)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                        }
                        
                        Button(action: {
                            handleApproval(approved: false, url: url)
                        }) {
                            HStack {
                                Image(systemName: "xmark.circle.fill")
                                Text("Deny")
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.red)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                        }
                    }
                    .padding()
                } else {
                    ProgressView()
                        .scaleEffect(1.5)
                        .padding()
                }
            } else {
                Text("No authentication request")
                    .font(.headline)
                    .foregroundColor(.secondary)
                
                Spacer()
            }
        }
        .padding()
        .navigationTitle("Authentication")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("Cancel") {
                    appState.auth2FAUrl = nil
                    appState.auth2FAUrlString = nil
                    appState.navigateToMain()
                }
            }
        }
    }
    
    // MARK: - Reading the Request
    // The name or code sent by the server, so the user knows what they are approving.
    private func extractUsername(from url: URL) -> String? {
        if let rawUrlString = appState.auth2FAUrlString {
            if let codeRange = rawUrlString.range(of: "code=") {
                let afterCode = rawUrlString[codeRange.upperBound...]
                var codeValue = ""
                if let endRange = afterCode.range(of: "&") {
                    codeValue = String(afterCode[..<endRange.lowerBound])
                } else {
                    codeValue = String(afterCode)
                }
                
                if let data = Data(base64Encoded: codeValue),
                   let username = String(data: data, encoding: .utf8) {
                    print("AuthView: Decoded username from base64: \(username)")
                    return username
                }
            }
            
            // Some servers send it as username instead.
            if let usernameRange = rawUrlString.range(of: "username=") {
                let afterUsername = rawUrlString[usernameRange.upperBound...]
                if let endRange = afterUsername.range(of: "&") {
                    return String(afterUsername[..<endRange.lowerBound])
                } else {
                    return String(afterUsername)
                }
            }
        }
        
        // Try reading it as a normal address.
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        return components?.queryItems?.first(where: { $0.name == "username" })?.value
    }
    
    // MARK: - Sending the Answer
    private func handleApproval(approved: Bool, url: URL) {
        isProcessing = true
        
        // Send the answer to the server.
        appState.meshAgent?.send2FAResponse(url: url, approved: approved)
        
        // Tell the user.
        let message = approved ? "Authentication approved" : "Authentication denied"
        NotificationManager.shared.showToast(message: message)
        
        // Go back after a second.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            appState.auth2FAUrl = nil
            appState.auth2FAUrlString = nil
            appState.navigateToMain()
        }
    }
}

// MARK: - Preview
struct AuthView_Previews: PreviewProvider {
    static var previews: some View {
        AuthView()
            .environmentObject(AppState.shared)
    }
}
