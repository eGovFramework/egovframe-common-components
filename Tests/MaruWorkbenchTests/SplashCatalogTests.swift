import Testing
@testable import MaruWorkbench

struct SplashCatalogTests {
    @Test func preservesVariantsAndFiltersByNameIDAndMemory() throws {
        let catalog = try SplashModel.parse("""
        # MODEL\tNAME\tMEMORY\tSIZE\tABOUT
        unsloth/Qwen3.6-35B-A3B-GGUF:UD-Q4_K_M\tQwen3.6-35B-A3B\t36\t24\tFast
        mlx-community/Qwen3.6-35B-A3B-4bit\tQwen3.6-35B-A3B\t36\t21\tFast
        unsloth/Qwen3.6-35B-A3B-GGUF:UD-Q2_K_XL\tQwen3.6-35B-A3B\t16\t14\tFast
        ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:IQ3_S\tQwen Flash Next\t96\t86\tMost capable
        """)
        let small = SplashModel(id: "unsloth/Qwen3.6-35B-A3B-GGUF:UD-Q2_K_XL", name: "Qwen3.6-35B-A3B", memoryGB: 16, sizeGB: 14)
        #expect(SplashModel.filtered(catalog, query: " qWeN ", memoryGB: 16) == [small])
        #expect(SplashModel.filtered(catalog, query: "Q2_k", memoryGB: nil) == [small])
        #expect(SplashModel.filtered(catalog, query: "mlx", memoryGB: 24).isEmpty)
        #expect(SplashModel.filtered(catalog, query: "", memoryGB: 36).map(\.sizeGB) == [24, 21, 14])
        #expect(SplashModel.filtered(catalog, query: "flash next", memoryGB: nil).map(\.sizeGB) == [86])
    }

    @Test func rejectsUnsafeModelArguments() {
        for id in ["", "--help", "-flag/name", "../repo", "org/..", "/tmp/repo", "org/model/file",
                   "https://host/repo", "org/repo:", "org/repo:q:4", "org/repo:--help", "org/repo;id",
                   "org/repo\0", "org/repo\r", "org/repo\t", "org/repo ", "org/repo@main", "org/repo:$(id)"] {
            #expect(throws: SprintIssue.self) {
                try SplashModel.parse("\(id)\tModel\t16\t12\tFast")
            }
        }
    }

    @Test func rejectsAmbiguousAndIncompleteCatalogs() {
        let row = "org/model\tModel\t16\t12\tFast"
        for bad in ["# comments only", "\(row)\n\(row)", "org/model\tModel\t16",
                    "org/model\tModel\t-1\t12\tFast", "org/model\tModel\t16\t0\tFast",
                    "org/model\tModel\t16\t12 GB\tFast"] {
            #expect(throws: SprintIssue.self) { try SplashModel.parse(bad) }
        }
    }
}
