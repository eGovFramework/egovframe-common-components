package egovframework.com.cmm.service;

import javax.imageio.ImageIO;

import java.util.Set;

import java.util.HashSet;

import java.io.ByteArrayInputStream;

import java.awt.image.BufferedImage;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.UnsupportedEncodingException;
import java.sql.Timestamp;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Map.Entry;

import org.apache.commons.io.FilenameUtils;
import org.apache.commons.lang.StringUtils;
import org.egovframe.rte.fdl.cmmn.exception.BaseRuntimeException;
import org.egovframe.rte.fdl.cmmn.exception.FdlException;
import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;
import org.springframework.util.FileCopyUtils;
import org.springframework.web.multipart.MultipartFile;

import egovframework.com.cmm.EgovWebUtil;
import jakarta.annotation.Resource;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

/**
 * 파일 관리 유틸리티
 * 
 * @author 공통 서비스 개발팀 이삼섭
 * @since 2009. 02. 13
 * @version 1.0
 * @see
 * 
 *      <pre>
 *  == 개정이력(Modification Information) ==
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.02.13  이삼섭          최초 생성
 *   2011.08.09  서준식          utl.fcc패키지와 Dependency제거를 위해 getTimeStamp()메서드 추가
 *   2017.03.03  조성원          시큐어코딩(ES)-부적절한 예외 처리[CWE-253, CWE-440, CWE-754]
 *   2020.10.26  신용호          parseFileInf(List<MultipartFile> files ...) 추가
 *   2022.11.11  김혜준          시큐어코딩 처리
 *   2024.12.04  신용호          downFile() KISA 시큐어코딩 처리
 *   2025.05.26  이백행          PMD로 소프트웨어 보안약점 진단하고 제거하기-FormalParameterNamingConventions(공식 매개변수 명명 규칙), CloseResource(리소스 닫기), LocalVariableNamingConventions(지역 변수 명명 규칙), AssignmentInOperand(피연산자의 할당)
 *   2026.07.15  EricSeokgon     다운로드 Content-Disposition 헤더 이름 수정
 *   2026.08.25  이기하          downFile(request, response) 원본 파일명 속성키를 가이드 기준(orginFile)으로 통일
 *
 *      </pre>
 */
@Component("EgovFileMngUtil")
public class EgovFileMngUtil {

	private static final Logger LOGGER = LoggerFactory.getLogger(EgovFileMngUtil.class);
	private static final String FILE_STORE_PATH = EgovProperties.getProperty("Globals.fileStorePath");

	@Resource(name = "egovFileIdGnrService")
	private EgovIdGnrService idgenService;

	/**
	 * 첨부파일에 대한 목록 정보를 취득한다.
	 *
	 * @param files
	 * @return
	 * @throws Exception
	 */
	public List<FileVO> parseFileInf(Map<String, MultipartFile> files, String keyStr, int fileKeyParam,
			String atchFileId, String storePath) {
		return parseFileInf(files, keyStr, fileKeyParam, atchFileId, storePath, false);
	}

	/**
	 * 이미지 업로드 확장자 allowlist
	 * 2026.07.30 보안 조치 - globals.properties의 Globals.fileUpload.Extensions.Image 값을 사용한다.
	 */
	private static final Set<String> IMAGE_EXTENSIONS = parseExtensions(
			EgovProperties.getProperty("Globals.fileUpload.Extensions.Image"));

	/**
	 * globals.properties에 정의된 콤마(,) 구분 확장자 문자열(예: ".gif,.jpg,.jpeg,.png,.bmp")을
	 * 선행 점(.)이 제거된 대문자 확장자 Set으로 변환한다.
	 *
	 * @param extensionsCsv 콤마로 구분된 확장자 화이트리스트 문자열
	 * @return 대문자·점(.) 없는 확장자로 구성된 Set
	 */
	private static Set<String> parseExtensions(String extensionsCsv) {
		Set<String> extensions = new HashSet<>();
		if (StringUtils.isEmpty(extensionsCsv)) {
			return extensions;
		}
		for (String ext : extensionsCsv.split(",")) {
			String trimmed = ext.trim();
			if (trimmed.startsWith(".")) {
				trimmed = trimmed.substring(1);
			}
			if (!trimmed.isEmpty()) {
				extensions.add(trimmed.toUpperCase(Locale.ROOT));
			}
		}
		return extensions;
	}

	/**
	 * 2026.07.30 보안 조치 - 화면(JSP) 클라이언트측 검증 등에 전달할 이미지 전용 확장자 화이트리스트 CSV를 반환한다.
	 *
	 * @return Globals.fileUpload.Extensions.Image 값 (예: ".gif,.jpg,.jpeg,.png,.bmp")
	 */
	public static String getImageUploadExtensions() {
		return EgovProperties.getProperty("Globals.fileUpload.Extensions.Image");
	}

	/** 이미지 전용 업로드 최대 크기 기본값(16MB) — 설정이 없거나 숫자가 아니면 쓴다 */
	private static final long DEFAULT_IMAGE_MAX_SIZE = 16L * 1024L * 1024L;

	/**
	 * 이미지 전용 업로드 최대 크기(바이트). globals.properties 의 Globals.fileUpload.maxSize.Image 값을 쓴다.
	 * DB 에 바이너리로 저장하는 이미지(설문 템플릿)는 DB 패킷 한도(MySQL·Maria max_allowed_packet)보다 작아야 한다.
	 *
	 * @return 최대 크기(바이트)
	 */
	public static long getImageUploadMaxSize() {
		String raw = EgovProperties.getProperty("Globals.fileUpload.maxSize.Image");
		if (StringUtils.isEmpty(raw)) {
			return DEFAULT_IMAGE_MAX_SIZE;
		}
		try {
			return Long.parseLong(raw.trim());
		} catch (NumberFormatException e) {
			return DEFAULT_IMAGE_MAX_SIZE;
		}
	}

	/**
	 * 2026.07.30 보안 조치 - 업로드 파일명의 확장자가 이미지 allowlist에 포함되는지 확인한다.
	 *
	 * @param orignlFileNm 업로드된 파일의 원본 파일명
	 * @return 허용된 이미지 확장자이면 true
	 */
	public static boolean isAllowedImageExtension(String orignlFileNm) {
		if (StringUtils.isEmpty(orignlFileNm)) {
			return false;
		}
		String fileExt = FilenameUtils.getExtension(orignlFileNm).toUpperCase(Locale.ROOT);
		return IMAGE_EXTENSIONS.contains(fileExt);
	}

	/**
	 * 2026.07.30 보안 조치 - MultipartFile이 ImageIO로 디코딩 가능한 실제 이미지인지 검증한다.
	 * 확장자만 이미지로 위장한 HTML/JS 등 임의 바이트의 업로드를 차단한다.
	 *
	 * @param file 업로드된 MultipartFile
	 * @return 유효한 이미지이면 true
	 */
	public static boolean isValidImageFile(MultipartFile file) {
		if (file == null || file.isEmpty()) {
			return false;
		}
		try (InputStream imgIn = file.getInputStream()) {
			BufferedImage decoded = ImageIO.read(imgIn);
			return decoded != null;
		} catch (Exception e) {
			LOGGER.debug("이미지 디코딩 실패: {}", e.getMessage());
			return false;
		}
	}

	/**
	 * 2026.07.30 보안 조치 - 바이트 배열이 ImageIO로 디코딩 가능한 실제 이미지인지 검증한다.
	 *
	 * @param bytes 업로드된 파일의 원본 바이트
	 * @return 유효한 이미지이면 true
	 */
	public static boolean isValidImageBytes(byte[] bytes) {
		if (bytes == null || bytes.length == 0) {
			return false;
		}
		try (InputStream imgIn = new ByteArrayInputStream(bytes)) {
			BufferedImage decoded = ImageIO.read(imgIn);
			return decoded != null;
		} catch (Exception e) {
			LOGGER.debug("이미지 디코딩 실패: {}", e.getMessage());
			return false;
		}
	}

	/**
	 * 2026.07.30 보안 조치 - 첨부파일에 대한 목록 정보를 취득한다.
	 * imageOnly가 true인 경우, 확장자가 이미지 allowlist에 속하고
	 * 실제 바이트가 ImageIO로 디코딩 가능한 이미지인 경우에만 업로드를 허용한다(evil.svg/HTML 등 위장 업로드 차단).
	 *
	 * @param files
	 * @param imageOnly 이미지 파일만 허용할지 여부
	 * @return
	 * @throws Exception
	 */
	public List<FileVO> parseFileInf(Map<String, MultipartFile> files, String keyStr, int fileKeyParam,
			String atchFileId, String storePath, boolean imageOnly) {
		// 모든 파일을 검사한 후 저장해 유효하지 않은 묶음의 부분 저장을 방지한다.
		if (imageOnly) {
			for (MultipartFile image : files.values()) {
				if (image.isEmpty() && StringUtils.isEmpty(image.getOriginalFilename())) continue;
				if (!isAllowedImageExtension(image.getOriginalFilename()) || !isValidImageFile(image)) {
					throw new IllegalArgumentException("허용되지 않거나 유효하지 않은 이미지 파일입니다.");
				}
			}
		}
		int fileKey = fileKeyParam;

		String storePathString = "";
		String atchFileIdString = "";

		if (storePath == null || "".equals(storePath)) {
			storePathString = EgovProperties.getProperty("Globals.fileStorePath");
		} else {
			storePathString = EgovProperties.getProperty(storePath);
		}

		if (atchFileId == null || "".equals(atchFileId)) {
			try {
				atchFileIdString = idgenService.getNextStringId();
			} catch (FdlException e) {
				throw new BaseRuntimeException(e);
			}
		} else {
			atchFileIdString = atchFileId;
		}

		File saveFolder = new File(EgovWebUtil.filePathBlackList(storePathString));

		if (!saveFolder.exists() || saveFolder.isFile()) {
			// 2017.03.03 조성원 시큐어코딩(ES)-부적절한 예외 처리[CWE-253, CWE-440, CWE-754]
			if (saveFolder.mkdirs()) {
				LOGGER.debug("[file.mkdirs] saveFolder : Creation Success ");
			} else {
				LOGGER.error("[file.mkdirs] saveFolder : Creation Fail ");
			}
		}

		Iterator<Entry<String, MultipartFile>> itr = files.entrySet().iterator();
		MultipartFile file;
		List<FileVO> result = new ArrayList<FileVO>();
		FileVO fvo;

		while (itr.hasNext()) {
			Entry<String, MultipartFile> entry = itr.next();
			file = entry.getValue();
			String orginFileName = file.getOriginalFilename();
			if (StringUtils.isEmpty(orginFileName)) {
				continue;
			}

			// 2022.11.11 시큐어코딩 처리
			String fileExt = FilenameUtils.getExtension(orginFileName).toUpperCase();
			String newName = keyStr + getTimeStamp() + fileKey;
			long size = file.getSize();
			String filePath = storePathString + File.separator + newName;
			try {
				file.transferTo(new File(EgovWebUtil.filePathBlackList(filePath)));
			} catch (IllegalStateException | IOException e) {
				throw new BaseRuntimeException(e);
			}

			fvo = new FileVO();
			fvo.setFileExtsn(fileExt);
			fvo.setFileStreCours(storePathString);
			fvo.setFileMg(Long.toString(size));
			fvo.setOrignlFileNm(orginFileName);
			fvo.setStreFileNm(newName);
			fvo.setAtchFileId(atchFileIdString);
			fvo.setFileSn(String.valueOf(fileKey));
			result.add(fvo);

			fileKey++;
		}

		return result;
	}

	/**
	 * 첨부파일에 대한 목록 정보를 취득한다.
	 *
	 * @param files
	 * @return
	 */
	public List<FileVO> parseFileInf(List<MultipartFile> files, String keyStr, int fileKeyParam, String atchFileId,
			String storePath) {
		int fileKey = fileKeyParam;

		String storePathString = "";
		String atchFileIdString = "";

		if (storePath == null || "".equals(storePath)) {
			storePathString = EgovProperties.getProperty("Globals.fileStorePath");
		} else {
			storePathString = EgovProperties.getProperty(storePath);
		}

		if (atchFileId == null || "".equals(atchFileId)) {
			try {
				atchFileIdString = idgenService.getNextStringId();
			} catch (FdlException e) {
				throw new BaseRuntimeException(e);
			}
		} else {
			atchFileIdString = atchFileId;
		}

		File saveFolder = new File(EgovWebUtil.filePathBlackList(storePathString));

		if (!saveFolder.exists() || saveFolder.isFile()) {
			// 2017.03.03 조성원 시큐어코딩(ES)-부적절한 예외 처리[CWE-253, CWE-440, CWE-754]
			if (saveFolder.mkdirs()) {
				LOGGER.debug("[file.mkdirs] saveFolder : Creation Success ");
			} else {
				LOGGER.error("[file.mkdirs] saveFolder : Creation Fail ");
			}
		}

		List<FileVO> result = new ArrayList<FileVO>();
		FileVO fvo;

		for (MultipartFile file : files) {

			String orginFileName = file.getOriginalFilename();
			if (StringUtils.isEmpty(orginFileName)) {
				continue;
			}

			// 2022.11.11 시큐어코딩 처리
			String fileExt = FilenameUtils.getExtension(orginFileName).toUpperCase();
			String newName = keyStr + getTimeStamp() + fileKey;
			long size = file.getSize();
			String filePath = storePathString + File.separator + newName;
			try {
				file.transferTo(new File(EgovWebUtil.filePathBlackList(filePath)));
			} catch (IllegalStateException | IOException e) {
				throw new BaseRuntimeException(e);
			}

			fvo = new FileVO();
			fvo.setFileExtsn(fileExt);
			fvo.setFileStreCours(storePathString);
			fvo.setFileMg(Long.toString(size));
			fvo.setOrignlFileNm(orginFileName);
			fvo.setStreFileNm(newName);
			fvo.setAtchFileId(atchFileIdString);
			fvo.setFileSn(String.valueOf(fileKey));

			result.add(fvo);

			fileKey++;
		}

		return result;
	}

	/**
	 * 첨부파일을 서버에 저장한다.
	 *
	 * @param file
	 * @param newName
	 * @param stordFilePath
	 */
	protected void writeUploadedFile(MultipartFile file, String newName) {
		File cFile = new File(FILE_STORE_PATH);

		if (!cFile.isDirectory()) {
			boolean flag = cFile.mkdir();
			if (!flag) {
				throw new BaseRuntimeException("Directory creation Failed ");
			}
		}

		String writeFilePath = EgovWebUtil
				.filePathBlackList(FILE_STORE_PATH + File.separator + FilenameUtils.getName(newName));

		try (InputStream stream = file.getInputStream(); OutputStream bos = new FileOutputStream(writeFilePath);) {
			FileCopyUtils.copy(stream, bos);
		} catch (FileNotFoundException e) {
			throw new BaseRuntimeException(e);
		} catch (IOException e) {
			throw new BaseRuntimeException(e);
		}
	}

	/**
	 * 서버의 파일을 다운로드한다.
	 *
	 * @param request
	 * @param response
	 */
	public static void downFile(HttpServletRequest request, HttpServletResponse response) {

		String downFileName = resolveRequestAttribute(request, "downFile");

		File file = new File(EgovWebUtil.filePathBlackList(FILE_STORE_PATH + File.separator + downFileName));
		// File file = new File(EgovWebUtil.filePathBlackList(downFileName,FILE_STORE_PATH));

		if (!file.exists()) {
			throw new BaseRuntimeException(downFileName);
		}

		if (!file.isFile()) {
			throw new BaseRuntimeException(downFileName);
		}

		response.setContentType("application/x-msdownload");
		response.setHeader("Content-Disposition", buildContentDispositionHeader(request));
		response.setHeader("Content-Transfer-Encoding", "binary");
		response.setHeader("Pragma", "no-cache");
		response.setHeader("Expires", "0");

		try (BufferedInputStream fin = new BufferedInputStream(new FileInputStream(file));
				BufferedOutputStream outs = new BufferedOutputStream(response.getOutputStream());) {
			FileCopyUtils.copy(fin, outs);
		} catch (FileNotFoundException e) {
			throw new BaseRuntimeException(e);
		} catch (IOException e) {
			throw new BaseRuntimeException(e);
		}
	}

	/**
	 * request attribute 값을 조회한다. 값이 없으면 빈 문자열을 반환한다.
	 *
	 * @param request
	 * @param attributeName
	 * @return
	 */
	static String resolveRequestAttribute(HttpServletRequest request, String attributeName) {
		Object attributeValue = request.getAttribute(attributeName);
		return (attributeValue == null) ? "" : (String) attributeValue;
	}

	/**
	 * 표준프레임워크 파일 다운로드 가이드가 안내하는 request attribute("orginFile")에서 원본 파일명을 읽어
	 * Content-Disposition 응답 헤더값을 구성한다.
	 *
	 * @param request
	 * @return
	 */
	static String buildContentDispositionHeader(HttpServletRequest request) {
		String orgFileName = resolveRequestAttribute(request, "orginFile").replaceAll("\r", "").replaceAll("\n", "");

		try {
			return "attachment; filename=" + new String(orgFileName.getBytes(), "UTF-8");
		} catch (UnsupportedEncodingException e) {
			throw new BaseRuntimeException(e);
		}
	}

	/**
	 * 첨부로 등록된 파일을 서버에 업로드한다.
	 *
	 * @param file
	 * @return
	 */
	public static HashMap<String, String> uploadFile(MultipartFile file) {

		HashMap<String, String> map = new HashMap<String, String>();
		long size = file.getSize();
		String orginFileName = file.getOriginalFilename();
		String fileExt = "";
		String newName = "";
		// 2022.11.11 시큐어코딩 처리
		if (StringUtils.isNotEmpty(orginFileName)) {
			fileExt = FilenameUtils.getExtension(orginFileName);
		}

		// 2012.11 KISA 보안조치
		newName = getTimeStamp();
		writeFile(file, newName);
		map.put(Globals.ORIGIN_FILE_NM, orginFileName);
		map.put(Globals.UPLOAD_FILE_NM, newName);
		map.put(Globals.FILE_EXT, fileExt);
		map.put(Globals.FILE_PATH, FILE_STORE_PATH);
		map.put(Globals.FILE_SIZE, String.valueOf(size));

		return map;
	}

	/**
	 * 파일을 실제 물리적인 경로에 생성한다.
	 *
	 * @param file
	 * @param newName
	 * @param stordFilePath
	 */
	protected static void writeFile(MultipartFile file, String newName) {
		File cFile = new File(EgovWebUtil.filePathBlackList(FILE_STORE_PATH));

		if (!cFile.isDirectory()) {
			// 2017.03.03 조성원 시큐어코딩(ES)-부적절한 예외 처리[CWE-253, CWE-440, CWE-754]
			if (cFile.mkdirs()) {
				LOGGER.debug("[file.mkdirs] saveFolder : Creation Success ");
			} else {
				LOGGER.error("[file.mkdirs] saveFolder : Creation Fail ");
			}
		}

		try (InputStream stream = file.getInputStream();
				OutputStream bos = new FileOutputStream(EgovWebUtil
						.filePathBlackList(FILE_STORE_PATH + File.separator + FilenameUtils.getName(newName)));) {

			FileCopyUtils.copy(stream, bos);
		} catch (IOException e) {
			throw new BaseRuntimeException(e);
		}
	}

	/**
	 * 서버 파일에 대하여 다운로드를 처리한다.
	 *
	 * @param response
	 * @param streFileNm  파일된 파일명
	 * @param orignFileNm
	 */
	public void downFile(HttpServletResponse response, String streFileNm, String orignFileNm) {
		String downFilePath = EgovWebUtil.filePathBlackList(FILE_STORE_PATH + File.separator + streFileNm);
		// String downFilePath =
		// EgovWebUtil.filePathBlackList(streFileNm,FILE_STORE_PATH);
		String orgFileName = orignFileNm;

		File file = new File(downFilePath);

		if (!file.exists()) {
			throw new BaseRuntimeException(downFilePath);
		}

		if (!file.isFile()) {
			throw new BaseRuntimeException(downFilePath);
		}

		long fSize = file.length();
		if (fSize > 0) {
			try (BufferedInputStream in = new BufferedInputStream(new FileInputStream(file));) {
				String mimetype = "application/x-msdownload";

				// response.setBufferSize(fSize);
				response.setContentType(mimetype);
				response.setHeader("Content-Disposition", "attachment; filename=" + orgFileName);
				response.setContentLengthLong(fSize);
				// response.setHeader("Content-Transfer-Encoding","binary");
				// response.setHeader("Pragma","no-cache");
				// response.setHeader("Expires","0");
				FileCopyUtils.copy(in, response.getOutputStream());
				response.getOutputStream().flush();
				response.getOutputStream().close();
			} catch (FileNotFoundException e) {
				throw new BaseRuntimeException(e);
			} catch (IOException e) {
				throw new BaseRuntimeException(e);
			}
		}

		/*
		 * String uploadPath = propertiesService.getString("fileDir");
		 * 
		 * File uFile = new File(uploadPath, requestedFile); int fSize = (int)
		 * uFile.length();
		 * 
		 * if (fSize > 0) { BufferedInputStream in = new BufferedInputStream(new
		 * FileInputStream(uFile));
		 * 
		 * String mimetype = "text/html";
		 * 
		 * //response.setBufferSize(fSize); response.setContentType(mimetype);
		 * response.setHeader("Content-Disposition", "attachment; filename=\"" +
		 * requestedFile + "\""); response.setContentLength(fSize);
		 * 
		 * FileCopyUtils.copy(in, response.getOutputStream()); in.close();
		 * response.getOutputStream().flush(); response.getOutputStream().close(); }
		 * else { response.setContentType("text/html"); PrintWriter printwriter =
		 * response.getWriter(); printwriter.println("<html>");
		 * printwriter.println("<br><br><br><h2>Could not get file name:<br>" +
		 * requestedFile + "</h2>"); printwriter.
		 * println("<br><br><br><center><h3><a href='javascript: history.go(-1)'>Back</a></h3></center>"
		 * ); printwriter.println("<br><br><br>&copy; webAccess");
		 * printwriter.println("</html>"); printwriter.flush(); printwriter.close(); }
		 * //
		 */

		/*
		 * response.setContentType("application/x-msdownload");
		 * response.setHeader("Content-Disposition", "attachment; filename=" + new
		 * String(orgFileName.getBytes(),"UTF-8" ));
		 * response.setHeader("Content-Transfer-Encoding","binary");
		 * response.setHeader("Pragma","no-cache"); response.setHeader("Expires","0");
		 * 
		 * BufferedInputStream fin = new BufferedInputStream(new FileInputStream(file));
		 * BufferedOutputStream outs = new
		 * BufferedOutputStream(response.getOutputStream()); int read = 0;
		 * 
		 * while ((read = fin.read(b)) != -1) { outs.write(b,0,read); }
		 * log.debug(this.getClass().getName()
		 * +" BufferedOutputStream Write Complete!!! ");
		 * 
		 * outs.close(); fin.close(); //
		 */
	}

	/**
	 * 공통 컴포넌트 utl.fcc 패키지와 Dependency 제거를 위해 내부 메서드로 추가 정의함 응용어플리케이션에서 고유값을 사용하기 위해
	 * 시스템에서 17자리의 TIMESTAMP값을 구하는 기능
	 *
	 * @param
	 * @return Timestamp 값
	 * @see
	 */
	private static String getTimeStamp() {

		String rtnStr = null;

		// 문자열로 변환하기 위한 패턴 설정(연도-월-일 시:분:초:초(자정이후 초))
		String pattern = "yyyyMMddhhmmssSSS";

		SimpleDateFormat sdfCurrent = new SimpleDateFormat(pattern, Locale.KOREA);
		Timestamp ts = new Timestamp(System.currentTimeMillis());

		rtnStr = sdfCurrent.format(ts.getTime());

		return rtnStr;
	}
}
