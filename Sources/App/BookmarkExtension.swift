import Foundation

// Offline hand-off: neither a listening socket nor access to the browser's files.
struct BookmarkSnapshot: Codable, Equatable {
    struct Row: Codable, Equatable {
        var id: String
        var parent: String?
        var order: Int
        var title: String
        var address: String?
        var createdFrom: UUID?
    }
    var profile: String
    var store: String
    var root: String
    var ancestors: [String]
    var folder: String
    var rows: [Row]

    func imported(over old: BookmarkProfile? = nil) throws -> [BookmarkEntry] {
        guard !profile.isEmpty, !store.isEmpty, !root.isEmpty, !ancestors.isEmpty,
              !rows.isEmpty, !rows.contains(where: { $0.id.isEmpty || $0.id == root }),
              Set(rows.map(\.id)).count == rows.count else { throw BookmarkIssue("빈 응답 또는 잘못된 프로필입니다.") }
        if let old {
            guard old.source?.profile == profile, old.source?.store == store, old.source?.root == root else {
                throw BookmarkIssue("프로필이나 브라우저 저장 영역이 달라졌습니다. 기존 연결을 유지합니다.")
            }
        }
        var known: [String: BookmarkEntry] = [:], additions: [UUID: BookmarkEntry] = [:]
        for item in old?.entries ?? [] {
            if let origin = item.origin { known[origin] = item } else { additions[item.id] = item }
        }
        var ids: [String: UUID] = [:], result: [BookmarkEntry] = []
        for row in rows {
            guard row.parent == nil || row.parent.flatMap({ ids[$0] }) != nil else { throw BookmarkIssue("승인 폴더 밖의 항목입니다.") }
            let previous = known[row.id] ?? row.createdFrom.flatMap { additions[$0] }
            var item = previous ?? BookmarkEntry(id: old?.originIDs[row.id] ?? UUID(), order: row.order, title: row.title)
            item.parent = row.parent.flatMap { ids[$0] }; item.order = row.order; item.origin = row.id
            item.title = row.title; item.address = row.address
            ids[row.id] = item.id; result.append(item)
        }
        try BookmarkProfile(browser: "", name: "", scope: folder, entries: result).validate()
        return result
    }

    struct Patch: Codable {
        let expected: BookmarkSnapshot
        let desired: [Row]
    }

    func patch(_ destination: BookmarkProfile) throws -> Patch {
        guard destination.source == self, destination.writable, !destination.entries.isEmpty else {
            throw BookmarkIssue("확장 연결과 쓰기 동의가 필요합니다. 빈 폴더 전체 삭제는 지원하지 않습니다.")
        }
        try destination.validate()
        var ids: [UUID: String] = [:], counters: [UUID?: Int] = [:]
        let desired = destination.ordered().map { item in
            let id = item.origin ?? "new:\(item.id.uuidString)"
            ids[item.id] = id
            let order = counters[item.parent, default: 0]
            counters[item.parent] = order + 1
            return Row(id: id, parent: item.parent.flatMap { ids[$0] }, order: order, title: item.title, address: item.address)
        }
        return Patch(expected: self, desired: desired)
    }
}

enum BookmarkExtension {
    static func installFiles(in directory: URL, firefox: Bool) throws {
        let folder = directory.appending(path: firefox ? "Workbench-Firefox" : "Workbench-Chromium")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let manifest = #"{"manifest_version":3,"name":"WorkBench Bookmarks","version":"1.0","permissions":["bookmarks","storage"],"action":{"default_popup":"index.html"}}"#
        for (name, text) in [("manifest.json", manifest), ("index.html", page), ("exchange.js", script)] {
            try Data(text.utf8).write(to: folder.appending(path: name), options: .withoutOverwriting)
        }
    }

    private static let page = #"""
    <!doctype html><meta charset="utf-8"><title>WorkBench</title>
    <body style="width:360px;font:14px system-ui;padding:12px">
    <strong>WorkBench · 시험 프로필만 사용</strong>
    <p>개인정보가 담긴 평문 파일입니다. 고정 루트·관리 폴더는 선택하지 마세요.</p>
    <label>저장 영역 이름 <input id="store" placeholder="같은 동기화 계정은 같은 이름"></label>
    <p id="path"></p><button id="up">상위 폴더</button> <select id="child"></select>
    <p><button id="read">선택한 하위 트리 저장</button></p>
    <label>반영 파일 <input type="file" id="patch" accept=".json"></label>
    <p id="status"></p><script src="exchange.js"></script>
    """#

    private static let script = #"""
    const api = globalThis.browser ?? chrome, bm = api.bookmarks, el = id => document.getElementById(id);
    let path = [], profile, busy = false;
    const check = ok => { if (!ok) throw Error('scope'); };
    const managed = n => n.unmodifiable || n.type === 'separator' || n.folderType === 'managed';
    const root = () => path.at(-1).id;
    async function run(fn) {
      if (busy) return;
      busy = true;
      try { await fn(); }
      catch { el('status').textContent = '권한·범위·변경 내역을 확인하세요. 중단된 경우 다시 내보내 비교하세요.'; }
      finally { busy = false; }
    }
    async function browse() {
      el('path').textContent = path.map(n => n.title || '루트').join(' / ');
      el('up').disabled = path.length < 2;
      el('read').disabled = el('patch').disabled = path.length < 3 || !!path.at(-1).folderType;
      el('child').replaceChildren(new Option('하위 폴더 선택', ''));
      for (const n of await bm.getChildren(root())) if (!n.url && !managed(n)) el('child').add(new Option(n.title, n.id));
    }
    el('up').onclick = () => run(async () => { if (path.length > 1) path.pop(); await browse(); });
    el('child').onchange = e => run(async () => { if (e.target.value) path.push((await bm.get(e.target.value))[0]); await browse(); });
    run(async () => {
      profile = (await api.storage.local.get('profile')).profile || crypto.randomUUID();
      await api.storage.local.set({profile});
      const id = location.protocol === 'moz-extension:' ? 'root________' : '0';
      path = [(await bm.get(id))[0]]; await browse();
    });
    async function snapshot() {
      const name = el('store').value.trim().toLowerCase();
      check(name && profile && path.length >= 3);
      for (let i=1;i<path.length;i++) {
        const [n] = await bm.get(path[i].id);
        check(!managed(n) && n.parentId === path[i-1].id);
        path[i] = n;
      }
      check(!path.at(-1).folderType);
      const rows = [];
      async function walk(id) {
        const list = await bm.getChildren(id);
        for (const [order,n] of list.entries()) {
          check(!managed(n) && !n.folderType && (!n.url || /^https?:\/\//i.test(n.url)));
          if (n.url) { const url = new URL(n.url); check(!url.username && !url.password); }
          rows.push({id:n.id,parent:id===root()?undefined:id,order,title:n.title,address:n.url});
          if (!n.url) await walk(n.id);
        }
      }
      await walk(root());
      const area = path.at(-1).syncing;
      return {profile,root:root(),store:area===false?'local:'+profile:'account:'+name,ancestors:path.slice(0,-1).map(n=>n.id),folder:path.at(-1).title,rows};
    }
    function download(data, name) {
      const a = document.createElement('a');
      a.href = URL.createObjectURL(new Blob([JSON.stringify(data)],{type:'application/json'}));
      a.download = 'Workbench-'+name+'.json'; a.click(); setTimeout(()=>URL.revokeObjectURL(a.href),5000);
    }
    el('read').onclick = () => run(async () => download(await snapshot(),'bookmarks'));
    const same = (a,b) => a.id===b.id && a.parent===b.parent && a.title===b.title && a.address===b.address && a.order===b.order;
    el('patch').onchange = e => run(async () => {
      const file = e.target.files[0]; e.target.value = ''; check(file && file.size < 33554432);
      const {expected:x,desired:d} = JSON.parse(await file.text()), current = await snapshot();
      function verify(s) {
        check(s.profile===x.profile && s.store===x.store && s.root===x.root && s.folder===x.folder &&
          JSON.stringify(s.ancestors)===JSON.stringify(x.ancestors) && s.rows.length && s.rows.length===x.rows.length && s.rows.every((r,i)=>same(r,x.rows[i])));
      }
      verify(current);
      const before = new Map(current.rows.map(r=>[r.id,r])), ids = new Map(), created = new Map(), desired = new Map(), counts = new Map();
      check(d.length);
      for (const r of d) {
        check(typeof r.id==='string' && !desired.has(r.id) && typeof r.title==='string' &&
          (r.parent===undefined || (desired.has(r.parent) && !desired.get(r.parent).address)) && r.order===(counts.get(r.parent)??0));
        if (r.address!==undefined) { const u = new URL(r.address); check(['http:','https:'].includes(u.protocol) && !u.username && !u.password); }
        check(before.has(r.id) ? !!before.get(r.id).address===!!r.address : /^new:[0-9a-f-]{36}$/i.test(r.id));
        counts.set(r.parent,r.order+1); desired.set(r.id,r);
      }
      const removed = current.rows.filter(r=>!desired.has(r.id)).reverse();
      const changed = d.filter(r=>!before.has(r.id)||!same(r,before.get(r.id)));
      check(confirm(`${current.folder} · 추가/수정 ${changed.length}개 · 삭제 ${removed.length}개\nWorkBench 백업을 확인했습니까? 브라우저 자체 동기화에도 전파될 수 있습니다.`));
      verify(await snapshot());
      async function inside(id) {
        while (id!==root()) {
          const [n] = await bm.get(id); check(!managed(n) && !n.folderType && n.parentId); id=n.parentId;
        }
      }
      for (const r of d) {
        const parentId = r.parent===undefined ? root() : ids.get(r.parent), old = before.get(r.id);
        await inside(parentId);
        let id = r.id;
        if (!old) {
          const n = await bm.create({parentId,index:r.order,title:r.title,...(r.address?{url:r.address}:{})});
          id=n.id; created.set(id,r.id.slice(4));
        } else {
          await inside(id);
          const [n] = await bm.get(id); check(n.title===old.title && n.url===old.address);
          if (n.title!==r.title || n.url!==r.address) await bm.update(id,{title:r.title,...(r.address?{url:r.address}:{})});
          if (n.parentId!==parentId || n.index!==r.order) await bm.move(id,{parentId,index:r.order});
        }
        ids.set(r.id,id);
      }
      for (const r of removed) {
        await inside(r.id);
        const [n] = await bm.get(r.id); check(n.title===r.title && n.url===r.address);
        if (!r.address) check(!(await bm.getChildren(r.id)).length);
        await bm.remove(r.id);
      }
      const actual = await snapshot();
      for (const r of actual.rows) r.createdFrom = created.get(r.id);
      download(actual,'result'); el('status').textContent='결과 파일을 WorkBench에서 다시 읽어 비교하세요.';
    });
    """#
}
