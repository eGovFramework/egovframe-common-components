import SwiftUI

struct AXHub: View {
    @ObservedObject var model: Model
    private let titles = ["Devices & local AI","Agent workflows","Public sector & SI","Supply chain","Knowledge & handover","Organization"]
    private let summaries = [
        ("Home·Brain 상태와 Splash 모델, 대기열","Home and Brain health, Splash models and queue"),
        ("Git 작업 분리와 역할별 검토, 병합","Isolated Git worktrees, role reviews and merge"),
        ("Java 17 프로젝트와 반입 파일 검증","Java 17 starters and offline artifact verification"),
        ("SBOM, 의존성, 비밀정보 검사와 보고서","SBOM, dependency and secret checks"),
        ("문서 검색과 근거가 표시된 산출물","Local search and source-linked handover drafts"),
        ("장치 보고와 승인된 정책, 감사 기록","Device reports, policy approvals and audit history")
    ]
    private let inks:[Color] = [.teal,.indigo,.blue,.orange,.purple,.green]
    var body: some View {
        Section {
            HStack(spacing:18) {
                Image(systemName:"mountain.2.fill").font(.system(size:34)).foregroundStyle(.teal)
                VStack(alignment:.leading,spacing:6) {
                    Text(model.english ? "AX workspace":"AX 작업 공간").font(.title.bold())
                    Text(model.english ? "Developer preview · Apple Silicon":"개발 미리보기 · Apple Silicon").foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Language",selection:$model.english) {
                    Text("한국어").tag(false)
                    Text("EN").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:120)
            }.padding(.vertical,10)
        }
        Section {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:225),spacing:14)],spacing:14) {
                ForEach(0..<6,id:\.self) { i in
                    Button {
                        model.projectPath = nil
                        model.tab = i+20
                    } label: {
                        VStack(alignment:.leading,spacing:10) {
                            HStack {
                                Image(systemName:icons[20+i]).font(.title2).foregroundStyle(inks[i])
                                Spacer()
                                Image(systemName:"arrow.up.right").foregroundStyle(.secondary)
                            }
                            Text(model.english ? titles[i] : pages[20+i]).font(.headline)
                            Text(model.english ? summaries[i].1:summaries[i].0)
                                .font(.callout).foregroundStyle(.secondary).lineLimit(3,reservesSpace:true)
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(14)
                         .background(inks[i].opacity(0.075),in:RoundedRectangle(cornerRadius:13))
                         .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(.vertical,6)
        }
        Section {
            Text(model.english ? "The language switch covers this overview. Actions and approval prompts are in Korean." : "현재 언어 선택은 이 화면에 적용됩니다. 프로젝트별 작업은 프로젝트 모음에서 시작할 수 있습니다.").foregroundStyle(.secondary)
            Button(model.english ? "Browse projects" : "프로젝트 모음 열기",systemImage:"square.grid.2x2") { model.tab=18 }
        }
    }
}
