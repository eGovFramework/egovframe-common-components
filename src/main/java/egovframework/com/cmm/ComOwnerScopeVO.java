package egovframework.com.cmm;

/**
 * 목록 조회 조건 + 조회 범위(작성자 본인 또는 관리자).
 *
 * <p>2026.12.10 KISA 보안취약점 조치(KVE-2026-3639 유사) - 상세 조회가 작성자 본인 또는 관리자로 제한된 기능의
 * 목록·건수 조회에 같은 경계를 적용하기 위한 VO. 조회 범위는 요청 파라미터로 바인딩하지 않고,
 * 컨트롤러가 로그인 정보로 채운다({@link #of(ComDefaultVO, String, boolean)}).</p>
 *
 * <p>매퍼에서는 {@code (#{adminAt} = 'Y' OR 작성자컬럼 = #{uniqId})} 로 쓴다.
 * 기본값(uniqId = "", adminAt = "N")으로는 아무 것도 조회되지 않는다.</p>
 */
public class ComOwnerScopeVO extends ComDefaultVO {

	private static final long serialVersionUID = 1L;

	/** 로그인 사용자 고유 ID */
	private String uniqId = "";

	/** 관리자 여부(Y/N) */
	private String adminAt = "N";

	/** 로그인 사용자 부서 ID. 부서 범위를 쓰는 목록에서만 채운다(없으면 null). */
	private String orgnztId;

	/**
	 * 요청 검색 조건을 복사하고 조회 범위를 붙인다.
	 *
	 * @param searchVO 요청 검색 조건
	 * @param uniqId   로그인 사용자 고유 ID
	 * @param admin    관리자 여부
	 * @return 조회 범위가 붙은 검색 조건
	 */
	public static ComOwnerScopeVO of(ComDefaultVO searchVO, String uniqId, boolean admin) {
		ComOwnerScopeVO scopeVO = new ComOwnerScopeVO();
		scopeVO.setSearchCondition(searchVO.getSearchCondition());
		scopeVO.setSearchKeyword(searchVO.getSearchKeyword());
		scopeVO.setSearchUseYn(searchVO.getSearchUseYn());
		scopeVO.setSearchKeywordFrom(searchVO.getSearchKeywordFrom());
		scopeVO.setSearchKeywordTo(searchVO.getSearchKeywordTo());
		scopeVO.setPageIndex(searchVO.getPageIndex());
		scopeVO.setPageUnit(searchVO.getPageUnit());
		scopeVO.setPageSize(searchVO.getPageSize());
		scopeVO.setFirstIndex(searchVO.getFirstIndex());
		scopeVO.setLastIndex(searchVO.getLastIndex());
		scopeVO.setRecordCountPerPage(searchVO.getRecordCountPerPage());
		scopeVO.uniqId = uniqId == null ? "" : uniqId;
		scopeVO.adminAt = admin ? "Y" : "N";
		return scopeVO;
	}

	/**
	 * KISA 보안취약점 조치(KVE-2026-3620) - 부서 범위까지 붙인다. 부서가 없으면 null 로 두어 부서 조건에 걸리지 않게 한다.
	 */
	public static ComOwnerScopeVO of(ComDefaultVO searchVO, String uniqId, String orgnztId, boolean admin) {
		ComOwnerScopeVO scopeVO = of(searchVO, uniqId, admin);
		scopeVO.orgnztId = orgnztId == null || orgnztId.trim().isEmpty() ? null : orgnztId;
		return scopeVO;
	}

	public String getOrgnztId() {
		return orgnztId;
	}

	public String getUniqId() {
		return uniqId;
	}

	public String getAdminAt() {
		return adminAt;
	}
}
