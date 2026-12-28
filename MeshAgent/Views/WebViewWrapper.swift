import SwiftUI
import WebKit

// Shows a web page inside the app.
struct WebViewWrapper: View {
    let url: URL
    @EnvironmentObject var appState: AppState
    @StateObject private var viewModel = WebViewModel()
    @State private var isInitialLoad = true
    
    var body: some View {
        ZStack {
            WebView(url: url, viewModel: viewModel)
                .edgesIgnoringSafeArea(.bottom)
                .opacity(viewModel.errorMessage != nil ? 0 : 1)
            
            if viewModel.isLoading && isInitialLoad {
                VStack(spacing: 16) {
                    ProgressView()
                        .scaleEffect(1.2)
                    Text("Loading...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(UIColor.systemBackground))
            }
            
            // The page didn't load.
            if let error = viewModel.errorMessage {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 50))
                        .foregroundColor(.orange)
                    
                    Text("Failed to Load Page")
                        .font(.headline)
                    
                    Text(error)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    
                    Button(action: {
                        viewModel.errorMessage = nil
                        isInitialLoad = true
                        viewModel.reload()
                    }) {
                        Text("Retry")
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(UIColor.systemBackground))
                .padding()
            }
        }
        .onValueChange(of: viewModel.isLoading) { loading in
            if !loading {
                isInitialLoad = false
            }
        }
        .navigationTitle("Mesh Agent")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack {
                    Button(action: {
                        viewModel.goBack()
                    }) {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!viewModel.canGoBack)
                    
                    Button(action: {
                        viewModel.goForward()
                    }) {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!viewModel.canGoForward)
                    
                    Button(action: {
                        viewModel.reload()
                    }) {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
    }
}

// MARK: - Web Page
struct WebView: UIViewRepresentable {
    let url: URL
    @ObservedObject var viewModel: WebViewModel
    
    func makeUIView(context: Context) -> WKWebView {
        assert(Thread.isMainThread, "WKWebView must be created on main thread")
        
        // These settings make pages open faster.
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        
        // Avoid a white flash before the page loads.
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        
        let request = URLRequest(url: self.url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
        webView.load(request)
        
        viewModel.webView = webView
        return webView
    }
    
    func updateUIView(_ uiView: WKWebView, context: Context) {
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    // MARK: - Loading and Errors
    class Coordinator: NSObject, WKNavigationDelegate {
        let parent: WebView
        
        init(_ parent: WebView) {
            self.parent = parent
        }
        
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.viewModel.isLoading = true
            parent.viewModel.errorMessage = nil
        }
        
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.viewModel.isLoading = false
            parent.viewModel.errorMessage = nil
            parent.viewModel.canGoBack = webView.canGoBack
            parent.viewModel.canGoForward = webView.canGoForward
        }
        
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.viewModel.isLoading = false
            let nsError = error as NSError
            
            // The page was only replaced by another one.
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            
            // Tell the user what went wrong.
            DispatchQueue.main.async {
                self.parent.viewModel.errorMessage = self.getErrorMessage(for: error)
            }
        }
        
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.viewModel.isLoading = false
            let nsError = error as NSError
            
            // The page was only replaced by another one.
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            
            // Tell the user what went wrong.
            DispatchQueue.main.async {
                self.parent.viewModel.errorMessage = self.getErrorMessage(for: error)
            }
        }
        
        private func getErrorMessage(for error: Error) -> String {
            let nsError = error as NSError
            
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet:
                return "No internet connection. Please check your network settings."
            case NSURLErrorTimedOut:
                return "The request timed out. Please try again."
            case NSURLErrorCannotFindHost:
                return "Cannot find the server. Please check the URL."
            case NSURLErrorCannotConnectToHost:
                return "Cannot connect to the server."
            case NSURLErrorSecureConnectionFailed, -1200:
                return "A secure connection could not be established. This may be a temporary issue."
            default:
                return error.localizedDescription
            }
        }
    }
}

// MARK: - Back, Forward and Reload
class WebViewModel: ObservableObject {
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var errorMessage: String?
    
    weak var webView: WKWebView?
    
    func goBack() {
        webView?.goBack()
    }
    
    func goForward() {
        webView?.goForward()
    }
    
    func reload() {
        webView?.reload()
    }
}

// MARK: - Preview
struct WebViewWrapper_Previews: PreviewProvider {
    static var previews: some View {
        WebViewWrapper(url: URL(string: "https://meshcentral.com")!)
            .environmentObject(AppState.shared)
    }
}
