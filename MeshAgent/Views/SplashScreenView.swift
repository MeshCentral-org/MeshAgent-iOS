//  Copyright © 2026 MeshCentral. All rights reserved.

import SwiftUI

// The short loading screen when the app starts. It looks the same as LaunchScreen, so the change
// isn't visible.
struct SplashScreenView: View {
    @State private var progress: Double = 0
    @State private var isComplete: Bool = false
    @State private var opacity: Double = 1.0

    var body: some View {
        ZStack {
            // Same color as LaunchScreen
            Color(red: 0.07, green: 0.07, blue: 0.13)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Same title as LaunchScreen
                Text("Mesh Agent")
                    .font(.system(size: 40, weight: .heavy))
                    .foregroundColor(Color.white.opacity(0.85))
                    .frame(height: 48)

                Spacer()
                    .frame(height: 8)

                // Same bar as LaunchScreen
                ZStack(alignment: .leading) {
                    // The empty bar
                    Rectangle()
                        .fill(Color.white.opacity(0.2))
                        .frame(width: 232, height: 4)

                    // The filled part
                    Rectangle()
                        .fill(Color.white.opacity(0.85))
                        .frame(width: 232 * progress, height: 4)
                }
                .cornerRadius(2)
            }
            .offset(y: -7)  // Lines it up with LaunchScreen.
            .opacity(opacity)
        }
        .onAppear {
            // Fill the bar.
            animateProgress()
        }
    }

    // MARK: - Loading Bar
    private func animateProgress() {
        // It takes 2 seconds.
        withAnimation(.easeInOut(duration: 2.0)) {
            progress = 1.0
        }

        // The bar is full.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation(.easeOut(duration: 0.3)) {
                opacity = 0.0
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                isComplete = true
            }
        }
    }
}

// MARK: - Switching to the App
// Shows the loading screen first, then the app.
struct SplashScreenWrapper<Content: View>: View {
    @State private var showingSplash = true
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ZStack {
            if showingSplash {
                SplashScreenView()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                    .zIndex(1)
            }

            content
                .opacity(showingSplash ? 0 : 1)
                .zIndex(0)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SplashComplete"))) {
            _ in
            withAnimation {
                showingSplash = false
            }
        }
        .onAppear {
            // Open the app after 2.5 seconds.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                withAnimation {
                    showingSplash = false
                }
            }
        }
    }
}

#Preview {
    SplashScreenView()
}
