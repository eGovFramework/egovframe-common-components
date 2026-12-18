package egovframework.com.cop.ems.service;

import egovframework.com.cmm.ComDefaultVO;

/**
 * 발송메일 목록 조회 조건.
 *
 * <p>2026.12.10 KISA 보안취약점 조치(KVE-2026-3639) - 목록·건수 조회를 상세 조회와 같은 경계(보낸 사람 본인 또는 관리자)로
 * 제한하기 위한 조회 범위를 담는다. 요청 파라미터로 바인딩하지 않고, 컨트롤러가 로그인 정보로 채운다.</p>
 *
 * <ul>
 * <li>{@code adminSearch = true} - 관리자: 전체 발송메일 조회</li>
 * <li>{@code adminSearch = false} - 그 외: {@code dsptchPerson}(로그인 ID)이 보낸 메일만 조회.
 * {@code dsptchPerson} 이 비어 있으면 아무 것도 조회하지 않는다.</li>
 * </ul>
 */
public class SndngMailSearchVO extends ComDefaultVO {

	private static final long serialVersionUID = 1L;

	/** 조회할 보낸 사람(로그인 ID) */
	private String dsptchPerson;

	/** 전체 조회 여부(관리자) */
	private boolean adminSearch;

	public String getDsptchPerson() {
		return dsptchPerson;
	}

	public void setDsptchPerson(String dsptchPerson) {
		this.dsptchPerson = dsptchPerson;
	}

	public boolean isAdminSearch() {
		return adminSearch;
	}

	public void setAdminSearch(boolean adminSearch) {
		this.adminSearch = adminSearch;
	}

	/**
	 * 조회 범위가 정해졌는지 확인한다.
	 *
	 * @return 관리자 조회이거나 보낸 사람이 지정돼 있으면 true
	 */
	public boolean hasScope() {
		return adminSearch || (dsptchPerson != null && !dsptchPerson.trim().isEmpty());
	}
}
