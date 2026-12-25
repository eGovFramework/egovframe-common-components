import Testing
@testable import MaruWorkbench

struct LocalEngineProbeTests {
    @Test func externalServersExcludeClientsHelpersAndUnrelatedLaunchers() {
        let ps = """
          20 1   512 /Applications/Ollama.app/Contents/Resources/ollama
          21 1   120 /opt/homebrew/bin/ollama
          22 1   100 /opt/homebrew/bin/llama-server
          23 1   250 /Applications/LM Studio.app/Contents/MacOS/LM Studio
          24 1   320 /tmp/home/.lmstudio/bin/llmster
          25 1   400 /Applications/LM Studio.app/Contents/Frameworks/LM Studio Helper
          26 1   300 /Applications/Splash.app/Contents/MacOS/Splash
          27 1   350 /usr/bin/python3
          28 1   350 /usr/bin/python3
          29 1   350 /usr/bin/python3
          30 1   250 /tmp/not-llama-server
          31 1   140 /bin/sh
        """
        let argv: [Int32: [String]] = [
            20: ["serve"], 21: ["run", "serve"], 27: ["/other/install/launcher.py", "serve"],
            28: ["/opt/splash/install/launcher.py", "list"], 29: ["-c", "/opt/splash/install/launcher.py", "serve"],
            31: ["-c", "ollama serve"]
        ]
        let samples = LocalEngineProbe.samples(owned: [:], ports: [:], processes: ps, listeners: "") { argv[$0] ?? [] }
        #expect(samples[.ollama]?.pids == [20])
        #expect(samples[.llama]?.pids == [22])
        #expect(samples[.studio]?.pids == [23, 24])
        #expect(samples[.splash]?.pids == [])
    }

    @Test func splashLauncherAndEngineShareOneTreeEvenWithOverlappingRoots() {
        let ps = """
        43 42 32 /tmp/model worker
        42 41 128 /opt/homebrew/opt/splash/libexec/engine/splash
        41 1 16 /opt/homebrew/opt/splash/libexec/python/bin/python3
        """
        let samples = LocalEngineProbe.samples(owned: [.splash: 42], ports: [.splash: 8080, .llama: 8080],
                                              processes: ps, listeners: "p41\nn127.0.0.1:8080\n") { _ in
            ["-s", "-u", "/opt/homebrew/opt/splash/libexec/install/launcher.py", "serve", "--model", "local"]
        }
        #expect(samples[.splash]?.pids == [41, 42, 43])
        #expect(samples[.splash]?.bytes == 176 * 1024)
        #expect(samples[.splash]?.ready == true)
        #expect(samples[.llama]?.occupied == true)
        #expect(samples[.llama]?.ready == false)
    }

    @Test func externalSplashListenerRequiresItsOwnEngineChild() {
        let ps = """
        71 70 128 /opt/homebrew/Cellar/splash/1.9.1/libexec/engine/splash
        70 1 32 python3.13
        72 1 64 /usr/bin/python3
        73 72 16 /usr/bin/worker
        """
        for listener in [70, 72] {
            let samples = LocalEngineProbe.samples(owned: [:], ports: [.splash: 8000], processes: ps,
                                                  listeners: "p\(listener)\nn127.0.0.1:8000") { _ in
                ["-u", "-P", "-m", "server.server"]
            }
            #expect(samples[.splash]?.pids == [70, 71])
            #expect(samples[.splash]?.bytes == 160 * 1024)
            #expect(samples[.splash]?.occupied == true)
            #expect(samples[.splash]?.ready == (listener == 70))
        }
    }

    @Test func ollamaWorkerDoesNotBlockIndependentLlamaServer() {
        let ps = """
        80 1 50 /opt/homebrew/bin/ollama
        81 80 20 /opt/runner
        82 81 700 /opt/llama-server
        83 1 200 /opt/homebrew/bin/llama-server
        """
        let samples = LocalEngineProbe.samples(owned: [:], ports: [.llama: 8081], processes: ps,
                                               listeners: "p83\nn127.0.0.1:8081") { _ in ["serve"] }
        #expect(samples[.ollama]?.bytes == 770 * 1024)
        #expect(samples[.llama]?.pids == [83])
        #expect(samples[.llama]?.bytes == 200 * 1024)
        #expect(samples[.llama]?.ready == true)
    }

    @Test func onlyLocalListenersInTheTreeCountAsReady() {
        let ps = """
        51 1 10 /usr/bin/wrapper
        52 51 20 /tmp/worker
        53 52 30 /tmp/http
        54 1 10 /opt/llama-server
        55 1 35 /opt/splash/engine/splash
        """
        let sockets = """
        p53
        n[::1]:1234
        n*:11434
        p54
        n192.168.0.1:8080
        p55
        n*:8081
        p99
        n127.0.0.1:8080
        """
        let samples = LocalEngineProbe.samples(owned: [.studio: 51, .ollama: 99],
                                              ports: [.studio: 1234, .ollama: 11434, .llama: 8080, .splash: 8081],
                                              processes: ps, listeners: sockets) { _ in [] }
        #expect(samples[.studio]?.ready == true)
        #expect(samples[.studio]?.bytes == 60 * 1024)
        #expect(samples[.ollama]?.pids == [])
        #expect(samples[.ollama]?.occupied == true)
        #expect(samples[.ollama]?.ready == false)
        #expect(samples[.llama]?.occupied == true)
        #expect(samples[.llama]?.ready == false)
        #expect(samples[.splash]?.ready == true)
    }
}
