package egovframework.com.sts.sst.web;

import java.util.List;

import org.egovframe.rte.psl.dataaccess.util.EgovMap;
import org.springframework.stereotype.Controller;
import org.springframework.ui.ModelMap;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.RequestMapping;

import egovframework.com.cmm.annotation.IncludedInfo;
import egovframework.com.cmm.annotation.RequireAdmin;
import egovframework.com.sts.com.StatsVO;
import egovframework.com.sts.sst.service.EgovScrinStatsService;
import egovframework.com.sym.mnu.mpm.service.EgovMenuManageService;
import javax.annotation.Resource;

/**
 * 화면 통계 검색 컨트롤러 클래스
 * 
 * @author 공통서비스 개발팀 박지욱
 * @since 2009.03.19
 * @version 1.0
 * @see
 *
 *      <pre>
 *  == 개정이력(Modification Information) ==
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.03.19  박지욱          최초 생성
 *   2011.06.30  이기하          패키지 분리(sts -> sts.sst)
 *   2011.08.26  정진오          IncludedInfo annotation 추가
 *   2025.07.03  이백행          컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-LocalVariableNamingConventions(final이 아닌 변수는 밑줄을 포함할 수 없음)
 *
 *      </pre>
 */
@Controller
public class EgovScrinStatsController {

	/** EgovConectStatsService */
	@Resource(name = "scrinStatsService")
	private EgovScrinStatsService scrinStatsService;

	/** EgovMenuManageService */
	@Resource(name = "meunManageService")
	private EgovMenuManageService menuManageService;

	/**
	 * 화면 통계를 조회한다
	 * 
	 * @param statsVO StatsVO
	 * @return String
	 * @exception Exception
	 */
	// KISA 보안취약점 조치(KVE-2026-3620) - 관리자 전용
	@RequireAdmin
	@IncludedInfo(name = "화면통계", listUrl = "/sts/sst/selectScrinStats.do", order = 150, gid = 30)
	@RequestMapping(value = "/sts/sst/selectScrinStats.do")
	public String selectUserStats(@ModelAttribute("statsVO") StatsVO statsVO, ModelMap model) throws Exception {

		// 트리메뉴 조회
		List<EgovMap> resultMenuList = menuManageService.selectMenuList();
		model.addAttribute("list_menulist", resultMenuList);

		if (statsVO.getFromDate() != null && !"".equals(statsVO.getFromDate())) {

			List<StatsVO> scrinStats = scrinStatsService.selectScrinStats(statsVO);
			// 그래프에 표시될 이미지 길이를 결정한다.
			float iMaxUnit = 50.0f;
			for (StatsVO scrinStat : scrinStats) {
				StatsVO sVo = scrinStat;
				int iCnt = sVo.getStatsCo();
				if (iCnt > 10 && iCnt <= 100) {
					if (iMaxUnit > 5.0f) {
						iMaxUnit = 5.0f;
					}
				} else if (iCnt > 100 && iCnt <= 1000) {
					if (iMaxUnit > 0.5f) {
						iMaxUnit = 0.5f;
					}
				} else if (iCnt > 1000) {
					if (iMaxUnit > 0.05f) {
						iMaxUnit = 0.05f;
					}
				}
			}
			statsVO.setMaxUnit(iMaxUnit);

			model.addAttribute("scrinStats", scrinStats);
			model.addAttribute("statsInfo", statsVO);
		}
		return "egovframework/com/sts/sst/EgovScrinStats";
	}
}