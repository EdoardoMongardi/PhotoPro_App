//
//  ContentView.swift
//  PhotoPro
//

import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraModel()

    private var evBinding: Binding<Double> {
        Binding(get: { Double(camera.ev) },
                set: { camera.ev = Float($0) })
    }

    var body: some View {
        ZStack {
            // Base preview layer (handles focus mapping + pinch)
            CameraPreview(
                session: camera.session,
                orientation: camera.previewOrientation,
                onTapToFocus: { camera.focusAndExpose(at: $0) },
                onPinch: { scale, state in camera.handlePinch(scale: scale, state: state) }
            )
            .ignoresSafeArea()

            // Live filtered overlay (WYSIWYG)
            if let cg = camera.previewCGImage {
                Image(decorative: cg, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .top) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(CameraModel.Preset.allCases, id: \.self) { p in
                        Button {
                            camera.preset = p
                        } label: {
                            Text(p.rawValue)
                                .font(.caption)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(camera.preset == p ? Color.white.opacity(0.9) : Color.black.opacity(0.35))
                                .foregroundStyle(camera.preset == p ? .black : .white)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                VStack(spacing: 6) {
                    HStack {
                        Text("Look").font(.caption).foregroundStyle(.white.opacity(0.9))
                        Spacer()
                        Text("\(Int(camera.presetIntensity * 100))%")
                            .font(.caption).foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(.horizontal, 24)

                    Slider(value: $camera.presetIntensity, in: 0...1)
                        .padding(.horizontal, 24)
                }

                HStack {
                    Image(systemName: "sun.min").foregroundStyle(.white)
                    Slider(value: evBinding, in: Double(camera.minEV)...Double(camera.maxEV))
                    Image(systemName: "sun.max").foregroundStyle(.white)
                }
                .padding(.horizontal, 24)

                Button(action: { camera.capture() }) {
                    Circle()
                        .fill(.white)
                        .frame(width: 72, height: 72)
                        .overlay(Circle().stroke(.black.opacity(0.2), lineWidth: 2))
                        .shadow(radius: 3)
                }
                .padding(.bottom, 8)
            }
            .padding(.top, 8)
            .background(.ultraThinMaterial)
        }
        .onAppear { camera.configure() }
        .onDisappear { camera.stop() }
    }
}
