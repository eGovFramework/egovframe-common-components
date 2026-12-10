package egovframework.com.uat.uia.service.impl;

import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.HashMap;
import java.util.Map;

import org.egovframe.rte.fdl.cmmn.EgovAbstractServiceImpl;
import org.springframework.stereotype.Service;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.config.EgovLoginConfig;
import egovframework.com.cmm.service.EgovProperties;
import egovframework.com.cop.ems.service.EgovSndngMailRegistService;
import egovframework.com.cop.ems.service.SndngMailVO;
import egovframework.com.uat.uia.service.EgovLoginService;
import egovframework.com.utl.fcc.service.EgovNumberUtil;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import egovframework.com.utl.sim.service.EgovFileScrty;
import jakarta.annotation.Resource;

/**
 * 일반 로그인, 인증서 로그인을 처리하는 비즈니스 구현 클래스
 * 
 * @author 공통서비스 개발팀 박지욱
 * @since 2009.03.06
 * @version 1.0
 * @see
 *
 *      <pre>
 *  == 개정이력(Modification Information) ==
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.03.20  홍길동          최초 생성
 *   2009.03.06  박지욱          최초 생성
 *   2011.08.26  서준식          EsntlId를 이용한 로그인 추가
 *   2014.12.08  이기하          암호화방식 변경(EgovFileScrty.encryptPassword)
 *   2017.07.21  장동한          로그인인증제한 작업
 *   2020.07.08  신용호          비밀번호를 수정한후 경과한 날짜 조회
 *   2021.05.30  정진오          디지털원패스 인증 회원 조회
 *   2024.10.29  이백행          불필요 형변환 제거 (mapLockUserInfo.get("lockAt") ), @Override 표기
 *   2025.07.31  이백행          2025년 컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-UselessParentheses(불필요한 괄호사용)
 *   2026.12.10  개발팀          KISA 보안취약점 조치(KVE-2026-3639) - 임시 비밀번호를 발송 기록에 남기지 않고, 발송 성공 후에만 비밀번호 변경
 *
 *      </pre>
 */
@Service("loginService")
public class EgovLoginServiceImpl extends EgovAbstractServiceImpl implements EgovLoginService {

	/** 임시 비밀번호 메일의 발송 기록에 본문 대신 남기는 문구(임시 비밀번호 없음) */
	static final String TEMP_PASSWORD_MAIL_RECORD = "고객님의 임시 비밀번호를 발송했습니다. (임시 비밀번호는 발송 기록에 저장하지 않습니다.)";

	/** 임시 비밀번호 유효 시간(분) 설정 키. 설정이 없으면 기본값을 쓴다. */
	static final String TMPR_PASSWORD_EXPIRE_MIN_KEY = "Globals.TmprPasswordExpireMin";
	static final int TMPR_PASSWORD_EXPIRE_MIN_DEFAULT = 30;

	private static final int TMPR_NONE = 0;
	private static final int TMPR_ACTIVE = 1;
	private static final int TMPR_EXPIRED = 2;

	@Resource(name = "loginDAO")
	private LoginDAO loginDAO;

	/** EgovSndngMailRegistService */
	@Resource(name = "sndngMailRegistService")
	private EgovSndngMailRegistService sndngMailRegistService;

	@Resource(name = "egovLoginConfig")
	EgovLoginConfig egovLoginConfig;

	/**
	 * 2011.08.26 EsntlId를 이용한 로그인을 처리한다
	 * 
	 * @param vo LoginVO
	 * @return LoginVO
	 * @exception Exception
	 */
	@Override
	public LoginVO actionLoginByEsntlId(LoginVO vo) throws Exception {

		LoginVO loginVO = loginDAO.actionLoginByEsntlId(vo);

		// 3. 결과를 리턴한다.
		if (loginVO != null && !loginVO.getId().equals("") && !loginVO.getPassword().equals("")) {
			return loginVO;
		} else {
			loginVO = new LoginVO();
		}

		return loginVO;
	}

	/**
	 * 일반 로그인을 처리한다
	 * 
	 * @param vo LoginVO
	 * @return LoginVO
	 * @exception Exception
	 */
	@Override
	public LoginVO actionLogin(LoginVO vo) throws Exception {

		// 1. 입력한 비밀번호를 암호화한다.
		String enpassword = EgovFileScrty.encryptPassword(vo.getPassword(), vo.getId());
		vo.setPassword(enpassword);

		// 2. 아이디와 암호화된 비밀번호가 DB와 일치하는지 확인한다.
		LoginVO loginVO = loginDAO.actionLogin(vo);

		// 3. 결과를 리턴한다.
		if (loginVO != null && !loginVO.getId().equals("") && !loginVO.getPassword().equals("")) {
			// 2026.12.10 KVE-2026-3639 - 유효 시간이 지난 임시 비밀번호로는 로그인할 수 없다
			if (tmprPasswordState(vo.getUserSe(), vo.getId(), enpassword) == TMPR_EXPIRED) {
				return new LoginVO();
			}
			return loginVO;
		} else {
			loginVO = new LoginVO();
		}

		return loginVO;
	}

	/**
	 * 인증서 로그인을 처리한다
	 * 
	 * @param vo LoginVO
	 * @return LoginVO
	 * @exception Exception
	 */
	@Override
	public LoginVO actionCrtfctLogin(LoginVO vo) throws Exception {

		// 1. DN값으로 ID, PW를 조회한다.
		LoginVO loginVO = loginDAO.actionCrtfctLogin(vo);

		// 3. 결과를 리턴한다.
		if (loginVO != null && !loginVO.getId().equals("") && !loginVO.getPassword().equals("")) {
			return loginVO;
		} else {
			loginVO = new LoginVO();
		}

		return loginVO;
	}

	/**
	 * 아이디를 찾는다.
	 * 
	 * @param vo LoginVO
	 * @return LoginVO
	 * @exception Exception
	 */
	@Override
	public LoginVO searchId(LoginVO vo) throws Exception {

		// 1. 이름, 이메일주소가 DB와 일치하는 사용자 ID를 조회한다.
		LoginVO loginVO = loginDAO.searchId(vo);

		// 2. 결과를 리턴한다.
		if (loginVO != null && !loginVO.getId().equals("")) {
			return loginVO;
		} else {
			loginVO = new LoginVO();
		}

		return loginVO;
	}

	/**
	 * 비밀번호를 찾는다.
	 * 
	 * @param vo LoginVO
	 * @return boolean
	 * @exception Exception
	 */
	@Override
	public boolean searchPassword(LoginVO vo) throws Exception {

		boolean result = true;

		// 1. 아이디, 이름, 이메일주소, 비밀번호 힌트, 비밀번호 정답이 DB와 일치하는 사용자 Password를 조회한다.
		LoginVO loginVO = loginDAO.searchPassword(vo);
		if (loginVO == null || loginVO.getPassword() == null || "".equals(loginVO.getPassword())) {
			return false;
		}

		// 2. 임시 비밀번호를 생성한다.(영+영+숫+영+영+숫+영+영=8자리)
		String newpassword = "";
		for (int i = 1; i <= 8; i++) {
			// 영자
			if (i % 3 != 0) {
				newpassword += EgovStringUtil.getRandomStr('a', 'z');
				// 숫자
			} else {
				newpassword += EgovNumberUtil.getRandomNum(0, 9);
			}
		}

		// 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639)
		// - 발송 기록(발송메일 내역·요청 XML)에는 임시 비밀번호를 남기지 않는다.
		// - 메일 발송에 성공한 뒤에만 비밀번호를 바꾼다. 발송에 실패하면 기존 비밀번호를 그대로 둔다.

		// 3. 임시 비밀번호를 이메일 발송한다.(메일연동솔루션 활용)
		SndngMailVO sndngMailVO = new SndngMailVO();
		sndngMailVO.setDsptchPerson("webmaster");
		sndngMailVO.setRecptnPerson(vo.getEmail());
		sndngMailVO.setSj("[MOIS] 임시 비밀번호를 발송했습니다.");
		sndngMailVO.setEmailCn("고객님의 임시 비밀번호는 " + newpassword + " 입니다. 발급 후 " + tmprPasswordExpireMin()
				+ "분 안에 로그인해 새 비밀번호로 변경해 주세요. 시간이 지나면 이 임시 비밀번호로는 로그인할 수 없습니다.");
		sndngMailVO.setAtchFileId("");

		result = sndngMailRegistService.insertSndngMail(sndngMailVO, TEMP_PASSWORD_MAIL_RECORD);
		if (!result) {
			return false;
		}

		// 4. 임시 비밀번호를 암호화하여 DB에 저장한다.
		LoginVO pwVO = new LoginVO();
		String enpassword = EgovFileScrty.encryptPassword(newpassword, vo.getId());
		pwVO.setId(vo.getId());
		pwVO.setPassword(enpassword);
		pwVO.setUserSe(vo.getUserSe());
		loginDAO.updatePassword(pwVO);

		// 5. 임시 비밀번호 발급 내역을 남긴다. 로그인 때 유효 시간을 확인하고, 로그인 후에는 변경을 강제하는 데 쓴다.
		registTmprPassword(vo.getUserSe(), vo.getId(), enpassword);

		return result;
	}

	/**
	 * 로그인인증제한을 조회한다.
	 * 
	 * @param vo LoginVO
	 * @return Map
	 * @exception Exception
	 */
	@Override
	public Map<?, ?> selectLoginIncorrect(LoginVO vo) throws Exception {
		return loginDAO.selectLoginIncorrect(vo);
	}

	/**
	 * 로그인인증제한을 처리한다.
	 * 
	 * @param vo LoginVO
	 * @param vo mapLockUserInfo
	 * @return String
	 * @exception Exception
	 */
	@Override
	public String processLoginIncorrect(LoginVO vo, Map<?, ?> mapLockUserInfo) throws Exception {
		String sRtnCode = "C";
		// KISA 보안약점 조치 (2018-10-29, 윤창원)
		String enpassword = EgovFileScrty.encryptPassword(vo.getPassword(), EgovStringUtil.isNullToString(vo.getId()));
		Map<String, String> mapParam = new HashMap<String, String>();
		mapParam.put("USER_SE", vo.getUserSe());
		mapParam.put("id", EgovStringUtil.isNullToString(vo.getId()));// KISA 보안약점 조치 (2018-10-29, 윤창원)
		// 잠김시
		if ("Y".equals(mapLockUserInfo.get("lockAt"))) {
			sRtnCode = "L";
			// 패드워드 인증시
		} else if (((String) mapLockUserInfo.get("userPw")).equals(enpassword)) {
			// LOCK 해제
			mapParam.put("updateAt", "E");
			loginDAO.updateLoginIncorrect(mapParam);
			sRtnCode = "E";
			// 패드워드 비인증시
		} else if (!"Y".equals(mapLockUserInfo.get("lockAt"))) {
			// LOCK 설정
			if (Integer.parseInt(String.valueOf(mapLockUserInfo.get("lockCnt"))) + 1 >= egovLoginConfig
					.getLockCount()) {
				mapParam.put("updateAt", "L");
				loginDAO.updateLoginIncorrect(mapParam);
				sRtnCode = "L";
				// LOCK 증가
			} else {
				mapParam.put("updateAt", "C");
				loginDAO.updateLoginIncorrect(mapParam);
				sRtnCode = "C";
			}
		}
		return sRtnCode;
	}

	/**
	 * 비밀번호를 수정한후 경과한 날짜를 조회한다.
	 * 
	 * @param vo LoginVO
	 * @return int
	 */
	@Override
	public int selectPassedDayChangePWD(LoginVO vo) {
		return loginDAO.selectPassedDayChangePWD(vo);
	}

	/**
	 * 디지털원패스 인증 회원 조회한다.
	 * 
	 * @param id
	 * @return LoginVO
	 * @exception Exception
	 */
	@Override
	public LoginVO onepassLogin(String id) throws Exception {
		LoginVO loginVO = loginDAO.onepassLogin(id);
		return loginVO;
	}

	// ------------------------------------------------------------ 임시 비밀번호 (2026.12.10 KVE-2026-3639)

	/**
	 * 임시 비밀번호 발급 내역과 비교한 상태. 발급 내역의 암호문이 지금 비밀번호와 같을 때만 임시 비밀번호로 본다.
	 * 다른 화면에서 비밀번호를 바꿨으면 암호문이 달라지므로 따로 표시를 지우지 않아도 임시 상태가 풀린다.
	 */
	private int tmprPasswordState(String userSe, String id, String enpassword) {
		Map<String, Object> key = tmprPasswordKey(userSe, id);
		Map<?, ?> issued = loginDAO.selectTmprPassword(key);
		if (issued == null) {
			return TMPR_NONE;
		}
		if (!EgovStringUtil.isNullToString(issued.get("password")).trim().equals(enpassword)) {
			// 이미 다른 비밀번호로 바뀌었다. 남은 발급 내역은 지운다.
			loginDAO.deleteTmprPassword(key);
			return TMPR_NONE;
		}
		String expirePnttm = EgovStringUtil.isNullToString(issued.get("expirePnttm")).trim();
		return formatPnttm(currentTimeMillis()).compareTo(expirePnttm) > 0 ? TMPR_EXPIRED : TMPR_ACTIVE;
	}

	private static Map<String, Object> tmprPasswordKey(String userSe, String id) {
		Map<String, Object> key = new HashMap<String, Object>();
		key.put("userSe", userSe);
		key.put("id", id);
		return key;
	}

	/** 임시 비밀번호 발급 내역을 남긴다. 같은 사용자의 이전 내역은 지운다. */
	private void registTmprPassword(String userSe, String id, String enpassword) {
		long now = currentTimeMillis();
		Map<String, Object> issued = tmprPasswordKey(userSe, id);
		issued.put("password", enpassword);
		issued.put("issuPnttm", formatPnttm(now));
		issued.put("expirePnttm", formatPnttm(now + tmprPasswordExpireMin() * 60000L));
		loginDAO.deleteTmprPassword(issued);
		loginDAO.insertTmprPassword(issued);
	}

	/** 임시 비밀번호 유효 시간(분). 설정이 없거나 잘못됐으면 기본값을 쓴다. */
	int tmprPasswordExpireMin() {
		try {
			int minutes = Integer.parseInt(EgovStringUtil.isNullToString(EgovProperties.getProperty(TMPR_PASSWORD_EXPIRE_MIN_KEY)).trim());
			return minutes > 0 ? minutes : TMPR_PASSWORD_EXPIRE_MIN_DEFAULT;
		} catch (RuntimeException e) {
			return TMPR_PASSWORD_EXPIRE_MIN_DEFAULT;
		}
	}

	/** 현재 시각. 테스트에서 바꿔 쓴다. */
	long currentTimeMillis() {
		return System.currentTimeMillis();
	}

	private static String formatPnttm(long millis) {
		return new SimpleDateFormat("yyyyMMddHHmmss").format(new Date(millis));
	}

	/**
	 * 로그인 사용자가 비밀번호 찾기로 발급된 임시 비밀번호를 아직 쓰고 있는지 확인한다.
	 */
	@Override
	public boolean isTemporaryPasswordInUse(LoginVO user) throws Exception {
		if (user == null || EgovStringUtil.isNullToString(user.getId()).isEmpty()
				|| EgovStringUtil.isNullToString(user.getUserSe()).isEmpty()) {
			return false;
		}
		Map<String, Object> key = tmprPasswordKey(user.getUserSe(), user.getId());
		Map<?, ?> issued = loginDAO.selectTmprPassword(key);
		if (issued == null) {
			return false;
		}
		// 지금 비밀번호가 발급한 임시 비밀번호와 같은지는 기존 로그인 조회(ID·암호문·사용자구분)로 확인한다
		LoginVO probe = new LoginVO();
		probe.setId(user.getId());
		probe.setUserSe(user.getUserSe());
		probe.setPassword(EgovStringUtil.isNullToString(issued.get("password")).trim());
		LoginVO matched = loginDAO.actionLogin(probe);
		if (matched == null || EgovStringUtil.isNullToString(matched.getId()).isEmpty()) {
			loginDAO.deleteTmprPassword(key);
			return false;
		}
		return true;
	}

	/**
	 * 임시 비밀번호를 새 비밀번호로 바꾼다.
	 *
	 * @return 성공하면 null, 실패하면 메시지 코드
	 */
	@Override
	public String changeTemporaryPassword(LoginVO user, String tmprPassword, String newPassword) throws Exception {
		if (user == null || EgovStringUtil.isNullToString(user.getId()).isEmpty() || tmprPassword == null
				|| newPassword == null || newPassword.isEmpty()) {
			return "fail.user.passwordUpdate1";
		}
		String enTmprPassword = EgovFileScrty.encryptPassword(tmprPassword, user.getId());
		Map<String, Object> key = tmprPasswordKey(user.getUserSe(), user.getId());
		Map<?, ?> issued = loginDAO.selectTmprPassword(key);
		if (issued == null || !EgovStringUtil.isNullToString(issued.get("password")).trim().equals(enTmprPassword)
				|| !isTemporaryPasswordInUse(user)) {
			return "fail.user.passwordUpdate1";
		}
		if (newPassword.equals(tmprPassword)) {
			return "fail.user.tmprPasswordSame";
		}

		LoginVO pwVO = new LoginVO();
		pwVO.setId(user.getId());
		pwVO.setUserSe(user.getUserSe());
		pwVO.setPassword(EgovFileScrty.encryptPassword(newPassword, user.getId()));
		loginDAO.updatePassword(pwVO);
		loginDAO.deleteTmprPassword(key);
		return null;
	}

}
