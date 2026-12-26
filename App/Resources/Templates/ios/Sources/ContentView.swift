import SwiftUI

struct ContentView: View {
    @State private var count = 0

    var body: some View {
        VStack(spacing: 20) {
            Text("__NAME__").font(.largeTitle.bold())
            Text("\(count)").font(.title).monospacedDigit()
            Button("Tippen") { count += 1 }.buttonStyle(.borderedProminent)
        }
        .padding()
    }
}
