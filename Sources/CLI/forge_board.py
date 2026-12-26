"""Only existing, unambiguous single-select values on this repository's own boards."""
import re

import forge
import git_accounts
from workbench import require


FIELDS = '''query($owner:String!, $name:String!, $number:Int!) {
  repository(owner:$owner, name:$name) {
    databaseId projectsV2(first:50) { pageInfo { hasNextPage } nodes { id } }
    issue(number:$number) {
      fullDatabaseId projectItems(first:20, includeArchived:false) {
        pageInfo { hasNextPage }
        nodes { id updatedAt isArchived project { id title url closed viewerCanUpdate }
          fieldValues(first:50) { pageInfo { hasNextPage } nodes {
            ... on ProjectV2ItemFieldSingleSelectValue { id name optionId updatedAt
              field { ... on ProjectV2SingleSelectField { id name updatedAt options { id name } } }
            }
          } }
        }
      }
    }
  }
}'''
UPDATE = '''mutation($input:UpdateProjectV2ItemFieldValueInput!) {
  updateProjectV2ItemFieldValue(input:$input) { projectV2Item { id } }
}'''


def fields(f):
    from forge_review import database_id
    require(f.gh, 'GitLab 프로젝트 보드에서는 이슈 라벨을 선택하세요.')
    _, issue = f.selected('issues')
    owner, name = f.target['name'].split('/')
    response = git_accounts.request(f.host, f.api.token, 'graphql', 'POST',
                                    dict(query=FIELDS, variables=dict(owner=owner, name=name, number=issue['number'])))
    require(not response.get('errors'), 'GitHub Projects와 이슈 읽기 권한을 확인하세요.')
    repo = response['data']['repository']
    current = repo['issue']
    require(repo['databaseId'] == f.target['id'] and current and
            issue['id'] == f'forge:{f.scope}:issues:{database_id(current)}', '보드의 이슈 대상이 변경됐습니다.')
    boards = repo['projectsV2']
    linked = {node['id'] for node in boards['nodes'] if node}
    items = current['projectItems']
    partial = boards['pageInfo']['hasNextPage'] or items['pageInfo']['hasNextPage']
    rows = []
    for item in items['nodes']:
        if not item or item['project']['id'] not in linked or item['isArchived']:
            continue
        board = item['project']
        require(re.fullmatch(r'https://github\.com/(?:orgs|users)/[\w.-]+/projects/[0-9]+', board['url']), '보드 주소를 확인하세요.')
        values = item['fieldValues']
        partial = partial or values['pageInfo']['hasNextPage']
        for value in values['nodes']:
            if not value or not value.get('field') or not value.get('optionId'):
                continue
            field = value['field']
            options = field['options']
            by_id = {opt['id']:opt['name'] for opt in options}
            require(len(by_id) == len(options) and len(set(by_id.values())) == len(options) and
                    by_id.get(value['optionId']) == value['name'], '보드 선택지가 변경됐거나 모호합니다. 공식 화면에서 확인하세요.')
            editable = board['viewerCanUpdate'] is True and not board['closed'] and not values['pageInfo']['hasNextPage']
            target = dict(projectId=board['id'], itemId=item['id'], fieldId=field['id'])
            version = forge.digest([issue['version'], board, item['id'], item['updatedAt'], value])
            rows.append(dict(id=forge.digest(target), number=0, title=board['title']+' · '+field['name'], detail=issue['title'],
                             state=value['name'], version=version, url=board['url'], target=target,
                             options=[opt for opt in options if opt['id'] != value['optionId']] if editable else []))
    note = '이 저장소에 연결된 보드의 기존 단일 선택 필드만 표시합니다. 스프린트 상태는 자동 변경하지 않습니다.'
    if partial:
        note += ' · 일부 생략: 공식 화면에서 전체 필드를 확인하세요.'
    return dict(rows=rows, web=issue['url'], more=False, note=note)


def change(f, choice):
    req = f.request
    matches = [row for row in fields(f)['rows'] if row['id'] == req['field']]
    require(len(matches) == 1 and matches[0]['version'] == req['fieldVersion'], '보드·필드 또는 원격 상태가 변경됐습니다. 다시 비교하세요.')
    row = matches[0]
    option = next((opt for opt in row['options'] if opt['id'] == choice), None)
    require(option, '보드 편집 권한 또는 이동할 값을 확인하세요.')
    before = row['detail']+'\n'+row['title']+' · '+row['state']+' → '+option['name']
    args = dict(row['target'], value=dict(singleSelectOptionId=choice))
    return before, row['version'], dict(query=UPDATE, variables=dict(input=args))
