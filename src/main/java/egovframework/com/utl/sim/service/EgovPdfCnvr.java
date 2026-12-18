/**
 *  Class Name : EgovPdfCnvr.java
 *  Description : xls,doc,ppt를 Pdf로 변환하는 화면 Business Interface class
 *  Modification Information
 *
 *     수정일         수정자                   수정내용
 *   -------    --------    ---------------------------
 *   2009.02.02    이 용          최초 생성
 *   2017.03.03          조성원 	    시큐어코딩(ES)-부적절한 예외 처리[CWE-253, CWE-440, CWE-754]
 *
 *  @author 공통 서비스 개발팀 이 용
 *  @since 2009. 02. 02
 *  @version 1.0
 *  @see
 * The type com.sun.star.lang.XeventListener cannot be resolved. It is indirectly referenced from required .class files
 *  Copyright (C) 2009 by EGOV  All right reserved.
 */

package egovframework.com.utl.sim.service;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.Iterator;

import org.apache.commons.io.FilenameUtils;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.web.multipart.MultipartFile;
import org.springframework.web.multipart.MultipartHttpServletRequest;
import org.springframework.web.util.WebUtils;

import com.artofsolving.jodconverter.DefaultDocumentFormatRegistry;
import com.artofsolving.jodconverter.DocumentConverter;
import com.artofsolving.jodconverter.DocumentFormat;
import com.artofsolving.jodconverter.openoffice.connection.SocketOpenOfficeConnection;
import com.artofsolving.jodconverter.openoffice.converter.OpenOfficeDocumentConverter;

import egovframework.com.cmm.EgovWebUtil;
import egovframework.com.cmm.service.EgovProperties;
import egovframework.com.cmm.util.EgovBasicLogger;
import egovframework.com.cmm.util.EgovResourceCloseHelper;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

public class EgovPdfCnvr {
	public static String addrIP = "";
	static final char FILE_SEPARATOR = File.separatorChar;
	// 최대 문자길이
	static final int MAX_STR_LEN = 1024;
	public static final int BUFF_SIZE = 2048;
	private static final Logger LOGGER = LoggerFactory.getLogger(EgovPdfCnvr.class);
	private static final String STORE_FILE_PATH = EgovProperties.getProperty("Globals.fileStorePath");

	/**
	 * <pre>
	 * Comment : doc, xls 파일등을 PDF변환 변환한다.
	 * </pre>
	 * @param String pdfFileSrc        doc, xls 파일 전체경로
	 * @param String targetPdf         변환파일명(확장자 제외)
	 * @return boolean  status         true/false 를 리턴한다.
	 * @version 1.0 (2009.02.10)
	 * @see
	 */
	public static boolean getPDF(String targetPdf, HttpServletRequest request, HttpServletResponse response) throws Exception {
		boolean status = false;

		try {
			MultipartHttpServletRequest mptRequest = WebUtils.getNativeRequest(request,MultipartHttpServletRequest.class);

			// 2022.01 Possible null pointer dereference due to return value of called method 조치
			if(mptRequest!= null) {
				Iterator<String> file_iter = mptRequest.getFileNames();
				DefaultDocumentFormatRegistry registry = new DefaultDocumentFormatRegistry();
				DocumentFormat pdfFormat = registry.getFormatByFileExtension("pdf");

				while (file_iter.hasNext()) {

					MultipartFile mFile = mptRequest.getFile(file_iter.next());

					// 2022.11.11 김혜준 시큐어코딩 처리
					if (mFile == null) {
						continue;
					}

					// 저장 파일명에는 확장자가 없으므로 원본 파일명의 확장자로 입력 형식을 정해 넘긴다. 모르는 형식은 저장하지 않는다
					DocumentFormat inputFormat = registry.getFormatByFileExtension(FilenameUtils.getExtension(EgovStringUtil.isNullToString(mFile.getOriginalFilename())));
					if (inputFormat == null || !inputFormat.isExportableTo(pdfFormat)) {
						status = false;
						continue;
					}

					String newName = "";

					//newName 은 Naming Convention에 의해서 생성
					newName = EgovStringUtil.getTimeStamp();
					writeFile(mFile, newName);

					File inputFile = new File(EgovWebUtil.filePathBlackList(STORE_FILE_PATH + File.separator + FilenameUtils.getName(newName)));

					if (inputFile.exists()) {

						// connect to an OpenOffice.org instance running on port 8100
						SocketOpenOfficeConnection connection = new SocketOpenOfficeConnection(8100);
						//원본 디렉토리에 targetPdf 명칭지정
						String valueFile = null;
						//KISA 보안약점 조치 (2018-10-29, 윤창원)
						valueFile = EgovStringUtil.isNullToString(inputFile.getParent()).replace('\\', FILE_SEPARATOR).replace('/', FILE_SEPARATOR);
						File outputFile = new File(valueFile + "/" + targetPdf + ".pdf");
						// convert
						DocumentConverter converter = new OpenOfficeDocumentConverter(connection);
						try {
							connection.connect();
							converter.convert(inputFile, inputFormat, outputFile, pdfFormat);
						} finally {
							// close the connection
							if (connection.isConnected()) {
								connection.disconnect();
							}

							if (inputFile.exists()) {
								//3. 삭제해줍니다.
								status = inputFile.delete();
							}
						}

						status = true;

					} else {
						status = false;
					}

				}

			}
		} catch (IOException ex) {
			EgovBasicLogger.debug("PDF converting error", ex);
			status = false;
		}

		// 메소드 종료 Log
		return status;
	}

	/**
	 * 파일을 실제 물리적인 경로에 생성한다.
	 * @param file
	 * @param newName
	 * @param stordFilePath
	 * @throws Exception
	 */
	protected static void writeFile(MultipartFile file, String newName) throws IOException {
		//2026.02.28 KISA 취약점 조치
		if (file == null || file.isEmpty()) {
			throw new IOException("업로드 파일이 없습니다.");
		}
		InputStream stream = null;
		OutputStream bos = null;

		try {

			stream = file.getInputStream();
			//2026.02.28 KISA 취약점 조치
			if (stream == null) {
				throw new IOException("업로드 파일 스트림을 열 수 없습니다.");
			}
	
			File cFile = new File(EgovWebUtil.filePathBlackList(STORE_FILE_PATH));

			if (!cFile.isDirectory()) {
				// 2017.03.03 조성원 시큐어코딩(ES)-부적절한 예외 처리[CWE-253, CWE-440, CWE-754]
				if (cFile.mkdirs()) {
					LOGGER.debug("[file.mkdirs] targetDir : Directory Creation Success");
				} else {
					LOGGER.error("[file.mkdirs] targetDir : Directory Creation Fail");
				}
			}

			bos = new FileOutputStream(EgovWebUtil.filePathBlackList(STORE_FILE_PATH + File.separator + FilenameUtils.getName(newName)));

			int bytesRead = 0;
			byte[] buffer = new byte[BUFF_SIZE];
			while ((bytesRead = stream.read(buffer, 0, BUFF_SIZE)) != -1) {
				bos.write(buffer, 0, bytesRead);
			}

		} finally {
			EgovResourceCloseHelper.close(bos, stream);
		}
	}
}