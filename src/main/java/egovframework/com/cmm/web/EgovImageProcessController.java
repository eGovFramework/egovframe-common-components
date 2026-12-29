package egovframework.com.cmm.web;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.util.Arrays;
import java.util.Base64;
import java.util.List;
import java.util.Map;

import org.apache.commons.lang.StringUtils;
import org.egovframe.rte.fdl.cmmn.exception.BaseRuntimeException;
import org.egovframe.rte.fdl.cryptography.EgovEnvCryptoService;
import org.springframework.stereotype.Controller;
import org.springframework.ui.ModelMap;
import org.springframework.util.FileCopyUtils;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;

import egovframework.com.cmm.EgovWebUtil;
import egovframework.com.cmm.SessionVO;
import egovframework.com.cmm.exception.EgovAccessDeniedException;
import egovframework.com.cmm.service.EgovFileMngService;
import egovframework.com.cmm.service.FileVO;
import egovframework.com.cmm.util.EgovAttachmentGrants;
import egovframework.com.cmm.util.EgovResourceCloseHelper;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import javax.annotation.Resource;
import javax.servlet.http.HttpServlet;
import javax.servlet.http.HttpServletRequest;
import javax.servlet.http.HttpServletResponse;

/**
 * EgovImageProcessController.java
 * 
 * @author 공통 서비스 개발팀 이삼섭
 * @since 2009. 4. 2.
 * @version
 * @see
 * 
 *      <pre>
 *  == 개정이력(Modification Information) ==
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.04.02  이삼섭          최초생성
 *   2014.03.31  유지보수         fileSn 오류수정
 *   2018.08.31  이정은          MimeType 중복설정 제거
 *   2019.11.29  신용호          KISA 보안약점 조치 : HTTP응답분할(HTTP_Response_Splitting,CRLF)취약점 조치
 *   2025.06.03  이백행          PMD로 소프트웨어 보안약점 진단하고 제거하기-LocalVariableNamingConventions(지역 변수 명명 규칙), CloseResource(리소스 닫기), AssignmentInOperand(피연산자의 할당)
 *
 *      </pre>
 */
@SuppressWarnings("serial")
@Controller
public class EgovImageProcessController extends HttpServlet {

	/** 암호화서비스 */
	@Resource(name = "egovEnvCryptoService")
	EgovEnvCryptoService cryptoService;

	@Resource(name = "EgovFileMngService")
	private EgovFileMngService fileService;

	/** getImage.do가 인라인(image/*)으로 제공할 수 있는 안전한 이미지 확장자 화이트리스트 */
	private static final List<String> SAFE_INLINE_IMAGE_EXTENSIONS =
			Arrays.asList("jpg", "jpeg", "png", "gif", "bmp", "webp");

	/**
	 * 첨부된 이미지에 대한 미리보기 기능을 제공한다.
	 *
	 * @param atchFileId
	 * @param fileSn
	 * @param sessionVO
	 * @param model
	 * @param response
	 */
	@RequestMapping("/cmm/fms/getImage.do")
	public void getImageInf(SessionVO sessionVO, ModelMap model, @RequestParam Map<String, Object> commandMap,
			HttpServletRequest request, HttpServletResponse response) {

		// 2026.07.13 KISA 보안취약점 조치
		if (!EgovUserDetailsHelper.isAuthenticated()) {
			throw new EgovAccessDeniedException("인증 정보가 없습니다.");
		}

		// 암호화된 atchFileId 를 복호화하고 동일한 세션인 경우만 다운로드할 수 있다. (2022.12.06 추가) - 파일아이디가 유추
		// 불가능하도록 조치
		String param_atchFileId = (String) commandMap.get("atchFileId");
		if (param_atchFileId == null || param_atchFileId.isEmpty()) {
			throw new EgovAccessDeniedException("권한이 없습니다.");
		}
		param_atchFileId = param_atchFileId.replaceAll(" ", "+");
		byte[] decodedBytes = Base64.getDecoder().decode(param_atchFileId);
		String decodedString = cryptoService.decrypt(new String(decodedBytes));
		if (decodedString == null || decodedString.isEmpty()) {
			throw new EgovAccessDeniedException("권한이 없습니다.");
		}
		String decodedSessionId = StringUtils.substringBefore(decodedString, "|");
		String decodedFileId = StringUtils.substringAfter(decodedString, "|");

		String fileSn = (String) commandMap.get("fileSn");

		String sessionId = request.getSession().getId();

		boolean isSameSessionId = StringUtils.equals(decodedSessionId, sessionId);

		if (!isSameSessionId) {
			throw new EgovAccessDeniedException("권한이 없습니다.");
		}

		// KISA 보안취약점 조치(KVE-2026-3621) - FileDown.do 와 같이, 서버가 이 세션에 토큰을 발급한 첨부만 허용한다.
		// 허가는 화면이 토큰을 만들 때(EgovFileMngController.encryptSession) 발급된다.
		EgovAttachmentGrants.assertDownloadAllowed(request, decodedFileId);

		FileVO vo = new FileVO();

		vo.setAtchFileId(decodedFileId);
		vo.setFileSn(fileSn);

		// ------------------------------------------------------------
		// fileSn이 없는 경우 마지막 파일 참조
		// ------------------------------------------------------------
		if (fileSn == null || fileSn.equals("")) {
			int newMaxFileSN = fileService.getMaxFileSN(vo);
			vo.setFileSn(Integer.toString(newMaxFileSN - 1));
		}
		// ------------------------------------------------------------

		FileVO fvo = fileService.selectFileInf(vo);
		if (fvo == null) {
			throw new EgovAccessDeniedException("권한이 없습니다.");
		}
		// 2026.07.13 KISA 보안취약점 조치 - fileSn을 atchFileId에 바인딩
		if (fvo.getAtchFileId() == null || !fvo.getAtchFileId().equals(decodedFileId)) {
			throw new EgovAccessDeniedException("권한이 없습니다.");
		}

		// KISA 보안취약점 조치(KVE-2026-3621) - 이미지 미리보기 전용이다. 이미지가 아닌 첨부는 내려주지 않는다.
		String imageExtsn = fvo.getFileExtsn() == null ? "" : fvo.getFileExtsn().toLowerCase();
		if (!SAFE_INLINE_IMAGE_EXTENSIONS.contains(imageExtsn)) {
			throw new EgovAccessDeniedException("권한이 없습니다.");
		}

		// String fileLoaction = fvo.getFileStreCours() + fvo.getStreFileNm();

		String fileStreCours = EgovWebUtil.filePathBlackList(fvo.getFileStreCours());
		String streFileNm = EgovWebUtil.filePathBlackList(fvo.getStreFileNm());
		File file = new File(fileStreCours, streFileNm);

		ByteArrayOutputStream bStream = null;

		try (FileInputStream fis = new FileInputStream(file); BufferedInputStream in = new BufferedInputStream(fis);) {
			bStream = new ByteArrayOutputStream();

			FileCopyUtils.copy(in, bStream);

			// 화이트리스트에 없는 확장자(svg, html 등)는 위에서 이미 거부했다.
			String type = "jpg".equals(imageExtsn) ? "image/jpeg" : "image/" + imageExtsn;
			response.setHeader("Content-Type", EgovWebUtil.removeCRLF(type));
			response.setHeader("X-Content-Type-Options", "nosniff");

			response.setContentLength(bStream.size());

			bStream.writeTo(response.getOutputStream());

			response.getOutputStream().flush();
			response.getOutputStream().close();

		} catch (IOException e) {
			throw new BaseRuntimeException(e);
		} finally {
			EgovResourceCloseHelper.close(bStream);
		}
	}

}
