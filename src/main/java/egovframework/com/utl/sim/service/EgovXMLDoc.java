/**
 *  Class Name : EgovXMLDoc.java
 *  Description : XML파일을 파싱하여 구조체 형태로 반환 또는 구조체 형태의 데이터를 XML파일로 저장하는 Business Interface class
 *  Modification Information
 *
 *     수정일         수정자                   수정내용
 *   -------    --------    ---------------------------
 *   2009.02.03    박지욱          최초 생성
 *   2022.11.11    김혜준          시큐어코딩 처리
 *   2024.10.29		LeeBaekHaeng	불필요 형변환 제거 (SndngMailDocument.Factory.parse(xmlFile);)
 *
 *  @author 공통 서비스 개발팀 박지욱
 *  @since 2009. 02. 03
 *  @version 1.0
 *  @see
 *
 *  Copyright (C) 2009 by MOPAS  All right reserved.
 */
package egovframework.com.utl.sim.service;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.LinkedHashMap;
import java.util.Map;

import javax.xml.parsers.DocumentBuilder;
import javax.xml.parsers.DocumentBuilderFactory;
import javax.xml.parsers.ParserConfigurationException;
import javax.xml.parsers.SAXParserFactory;
import javax.xml.transform.OutputKeys;
import javax.xml.transform.Result;
import javax.xml.transform.Source;
import javax.xml.transform.Transformer;
import javax.xml.transform.TransformerException;
import javax.xml.transform.TransformerFactory;
import javax.xml.transform.dom.DOMSource;
import javax.xml.transform.stream.StreamResult;

import org.apache.commons.io.FilenameUtils;
import org.apache.xmlbeans.XmlException;
import org.apache.xmlbeans.XmlOptions;
import org.egovframe.rte.fdl.cmmn.exception.BaseRuntimeException;
import org.w3c.dom.Document;
import org.w3c.dom.Element;
import org.w3c.dom.Node;
import org.w3c.dom.Text;
import org.xml.sax.SAXException;

import egovframework.com.cmm.service.EgovProperties;
import egovframework.com.cmm.util.EgovResourceCloseHelper;
import noNamespace.SndngMailDocument;

public class EgovXMLDoc {

	// 파일구분자
	static final char FILE_SEPARATOR = File.separatorChar;

	static final String ACCESS_EXTERNAL_DTD = "http://javax.xml.XMLConstants/property/accessExternalDTD";
	static final String ACCESS_EXTERNAL_STYLESHEET = "http://javax.xml.XMLConstants/property/accessExternalStylesheet";
	static final String EXTERNAL_GENERAL_ENTITIES = "http://xml.org/sax/features/external-general-entities";
	static final String EXTERNAL_PARAMETER_ENTITIES = "http://xml.org/sax/features/external-parameter-entities";
	static final String DISALLOW_DOCTYPE_DECL = "http://apache.org/xml/features/disallow-doctype-decl";

	/**
	 * XML파일을 파싱하여 메일발송 클래스(임의)에 내용을 담아 반환
	 * @param file XML파일
	 * @return SndngMailDocument mailDoc 메일발송 클래스(XML스키마를 통해 생성된 자바클래스)
	 */
	@Deprecated // sndng-mail-1.0.jar 의 생성 클래스는 XMLBeans 3 이상에서 동작하지 않는다(4.2 기반의 2.6.0 에서는 동작). writeElementsToXML / readElementsFromXML 을 쓴다.
	public static SndngMailDocument getXMLToClass(String file) {
		SndngMailDocument mailDoc = null;

		String storePathString = EgovProperties.getProperty("Globals.fileStorePath");
		File xmlFile = new File(storePathString,FilenameUtils.getName(file));
		if (xmlFile.exists() && xmlFile.isFile()) {
			// XXE 방지: DOCTYPE 선언 차단 및 외부 DTD 로딩 비활성화 (getXMLDocument/getXMLFile와 동일 수준)
			// XMLBeans 2.6.0 (4.2 기반) 에는 setDisallowDocTypeDeclaration / setLoadExternalDTD 가 없어
			// DOCTYPE 을 거부하는 XMLReader 를 직접 지정한다.
			try {
				mailDoc = (SndngMailDocument) SndngMailDocument.Factory.parse(xmlFile, newDoctypeRejectingOptions());
			} catch (XmlException | IOException | ParserConfigurationException | SAXException e) {
				throw new BaseRuntimeException(e);
			}
		}

		return mailDoc;
	}

	/**
	 * DOCTYPE 선언이 있는 XML 을 거부하는 XMLBeans 읽기 옵션을 만든다.
	 */
	static XmlOptions newDoctypeRejectingOptions() throws ParserConfigurationException, SAXException {
		SAXParserFactory factory = SAXParserFactory.newInstance();
		factory.setNamespaceAware(true);
		factory.setFeature(DISALLOW_DOCTYPE_DECL, true);
		factory.setFeature(EXTERNAL_GENERAL_ENTITIES, false);
		factory.setFeature(EXTERNAL_PARAMETER_ENTITIES, false);
		XmlOptions xmlOptions = new XmlOptions();
		xmlOptions.setLoadUseXMLReader(factory.newSAXParser().getXMLReader());
		return xmlOptions;
	}

	/**
	 * XML데이터를 XML파일로 저장
	 * @param mailDoc 사용자 임의 클래스(XML스키마를 통해 생성된 자바클래스)
	 * @param file 저장될 파일
	 * @return boolean 저장여부 True / False
	 */
	@Deprecated // sndng-mail-1.0.jar 의 생성 클래스는 XMLBeans 3 이상에서 동작하지 않는다(4.2 기반의 2.6.0 에서는 동작). writeElementsToXML / readElementsFromXML 을 쓴다.
	public static boolean getClassToXML(SndngMailDocument mailDoc, String file) {
		boolean result = false;

		FileOutputStream fos = null;
		String storePathString = EgovProperties.getProperty("Globals.fileStorePath");

		try {
			file = EgovFileTool.createNewFile(storePathString,FilenameUtils.getName(file));
			File xmlFile = new File(storePathString,FilenameUtils.getName(file));
			fos = new FileOutputStream(xmlFile);

			XmlOptions xmlOptions = new XmlOptions();
			xmlOptions.setSavePrettyPrint();
			xmlOptions.setSavePrettyPrintIndent(4);
			xmlOptions.setCharacterEncoding("UTF-8");
			String xmlStr = mailDoc.xmlText(xmlOptions);
			fos.write(xmlStr.getBytes(StandardCharsets.UTF_8));
			result = true;
		} catch (IOException e) {
			throw new BaseRuntimeException(e);
		} finally {
			EgovResourceCloseHelper.close(fos);
		}

		return result;
	}

	/**
	 * 요소 이름과 값의 목록을 루트 요소 하나짜리 XML 파일로 저장한다.
	 * 2026.12.10 메일 발송요청 XML 저장용. sndng-mail-1.0.jar 의 XMLBeans 생성 클래스는 현재 XMLBeans 버전에서
	 * 형식 정보를 읽지 못해 SndngMailDocument 로 변환되지 않으므로(ClassCastException) 생성 클래스를 거치지 않는다.
	 *
	 * @param rootName 루트 요소 이름
	 * @param elements 하위 요소 이름과 값(순서 유지)
	 * @param file     저장될 파일. 파일명만 쓰며 Globals.fileStorePath 아래에 저장한다.
	 * @return boolean 저장여부 True / False
	 */
	public static boolean writeElementsToXML(String rootName, Map<String, String> elements, String file) {
		String storePathString = EgovProperties.getProperty("Globals.fileStorePath");
		return writeElementsToXML(rootName, elements, new File(storePathString, FilenameUtils.getName(file)));
	}

	static boolean writeElementsToXML(String rootName, Map<String, String> elements, File xmlFile) {
		StringBuilder xml = new StringBuilder("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
		xml.append('<').append(rootName).append(">\n");
		for (Map.Entry<String, String> element : elements.entrySet()) {
			xml.append("    <").append(element.getKey()).append('>');
			xml.append(escapeXmlText(element.getValue()));
			xml.append("</").append(element.getKey()).append(">\n");
		}
		xml.append("</").append(rootName).append(">\n");

		try {
			File parent = xmlFile.getParentFile();
			if (parent != null && !parent.isDirectory() && !parent.mkdirs() && !parent.isDirectory()) {
				throw new IOException("Cannot create directory for XML file");
			}
			Files.write(xmlFile.toPath(), xml.toString().getBytes(StandardCharsets.UTF_8));
		} catch (IOException e) {
			throw new BaseRuntimeException(e);
		}
		return true;
	}

	/**
	 * writeElementsToXML 로 저장한 XML 파일을 읽어 루트 바로 아래 요소의 이름과 값을 반환한다.
	 * DOCTYPE 선언이 있는 문서는 거부한다(XXE 방지).
	 *
	 * @param file XML파일. 파일명만 쓰며 Globals.fileStorePath 아래에서 찾는다.
	 * @return 요소 이름과 값. 파일이 없으면 null
	 */
	public static Map<String, String> readElementsFromXML(String file) {
		String storePathString = EgovProperties.getProperty("Globals.fileStorePath");
		return readElementsFromXML(new File(storePathString, FilenameUtils.getName(file)));
	}

	static Map<String, String> readElementsFromXML(File xmlFile) {
		if (!xmlFile.exists() || !xmlFile.isFile()) {
			return null;
		}
		Map<String, String> elements = new LinkedHashMap<>();
		try {
			DocumentBuilderFactory factory = DocumentBuilderFactory.newInstance();
			factory.setFeature(DISALLOW_DOCTYPE_DECL, true);
			factory.setFeature(EXTERNAL_GENERAL_ENTITIES, false);
			factory.setFeature(EXTERNAL_PARAMETER_ENTITIES, false);
			factory.setXIncludeAware(false);
			factory.setExpandEntityReferences(false);
			Document document = factory.newDocumentBuilder().parse(xmlFile);
			for (Node node = document.getDocumentElement().getFirstChild(); node != null; node = node.getNextSibling()) {
				if (node.getNodeType() == Node.ELEMENT_NODE) {
					elements.put(node.getNodeName(), node.getTextContent());
				}
			}
		} catch (ParserConfigurationException | SAXException | IOException e) {
			throw new BaseRuntimeException(e);
		}
		return elements;
	}

	/** XML 텍스트로 쓸 수 없는 문자는 버리고 &amp; &lt; &gt; 와 CR 을 이스케이프한다. */
	private static String escapeXmlText(String text) {
		if (text == null) {
			return "";
		}
		StringBuilder escaped = new StringBuilder(text.length() + 16);
		for (int i = 0; i < text.length();) {
			int c = text.codePointAt(i);
			i += Character.charCount(c);
			boolean valid = c == 0x9 || c == 0xA || c == 0xD || (c >= 0x20 && c <= 0xD7FF) || (c >= 0xE000 && c <= 0xFFFD)
					|| (c >= 0x10000 && c <= 0x10FFFF);
			if (!valid) {
				continue;
			}
			if (c == '&') {
				escaped.append("&amp;");
			} else if (c == '<') {
				escaped.append("&lt;");
			} else if (c == '>') {
				escaped.append("&gt;");
			} else if (c == 0xD) {
				escaped.append("&#13;");
			} else {
				escaped.appendCodePoint(c);
			}
		}
		return escaped.toString();
	}

	/**
	 * XML 파일을 파싱하여 데이터를 조작할 수 있는 Document 객체를 반환
	 * @param xml XML파일
	 * @return Document document 문서객체
	 */
	public static Document getXMLDocument(String xml) {
		Document xmlDoc = null;
		FileInputStream fis = null;
		String storePathString = EgovProperties.getProperty("Globals.fileStorePath");

		try {
			File srcFile = new File(storePathString,FilenameUtils.getName(xml));
			if (srcFile.exists() && srcFile.isFile()) {
				fis = new FileInputStream(srcFile);
				DocumentBuilderFactory factory = DocumentBuilderFactory.newInstance();
				factory.setNamespaceAware(true);
				factory.setFeature(EgovXMLConstants.FEATURE_SECURE_PROCESSING, true);
				factory.setFeature(EXTERNAL_GENERAL_ENTITIES, false);
				factory.setFeature(EXTERNAL_PARAMETER_ENTITIES, false);
				factory.setAttribute(ACCESS_EXTERNAL_DTD, "");
				factory.setAttribute(ACCESS_EXTERNAL_STYLESHEET, "");
				factory.setExpandEntityReferences(false);
				DocumentBuilder builder;
				builder = factory.newDocumentBuilder();
				xmlDoc = builder.parse(fis);
			}
		} catch (ParserConfigurationException e) {
			throw new BaseRuntimeException(e);
		} catch (SAXException e) {
			throw new BaseRuntimeException(e);
		} catch (IOException e) {
			throw new BaseRuntimeException(e);
		} finally {
			EgovResourceCloseHelper.close(fis);
		}

		return xmlDoc;
	}

	/**
	 * Document의 최상의 Element로 이동
	 * @param document XML데이터
	 * @return Element root 루트
	 */
	public static Element getRootElement(Document document) {
		return document.getDocumentElement();
	}

	/**
	 * 하위에 새로운 Elemenet를 생성
	 * @param document XML데이터
	 * @param rt 추가될위치
	 * @param id 생성될 Element의 ID
	 * @return Element element 추가된 Element
	 */
	public static Element insertElement(Document document, Element rt, String id) {
		Element child;
		Element root;

		if (rt == null) {
			root = getRootElement(document);
		} else {
			root = rt;
		}
		child = document.createElement(id);
		root.appendChild(child);

		return child;
	}

	/**
	 * 하위에 문자열을 가지는 새로운 Elemenet를 생성
	 * @param document XML데이터
	 * @param rt 추가 위치
	 * @param id 생성될 Element의 ID
	 * @param text Element 하위에 들어갈 문자열
	 * @return Element element 추가된 Element
	 */
	public static Element insertElement(Document document, Element rt, String id, String text) {
		Element echild;
		Text tchild;
		Element root;

		if (rt == null) {
			root = getRootElement(document);
		} else {
			root = rt;
		}
		echild = document.createElement(id);
		root.appendChild(echild);
		tchild = document.createTextNode(text);
		echild.appendChild(tchild);

		return echild;
	}

	/**
	 * 하위에 문자열을 추가
	 * @param document XML데이터
	 * @param rt 추가 위치
	 * @param text Element 하위에 들어갈 문자열
	 * @return Element element 추가된 Element
	 */
	public static Text insertText(Document document, Element rt, String text) {
		Text tchild;
		Element root;

		if (rt == null) {
			root = getRootElement(document);
		} else {
			root = rt;
		}
		tchild = document.createTextNode(text);
		root.appendChild(tchild);

		return tchild;
	}

	/**
	 * 마지막으로 입력되었거나 참조된 XML Node의 상위 Element를 리턴
	 * @param current 현재노드
	 * @return Element parent 상위노드
	 */
	public static Element getParentNode(Element current) {
		Node parent = current.getParentNode();
		return (Element) parent;
	}

	/**
	 * Document 객체를 XML파일로 저장
	 * @param document 문서객체
	 * @param file 저장될 파일
	 * @return boolean 저장여부 True / False
	 */
	public static boolean getXMLFile(Document document, String file) {
		boolean retVal = false;
		String storePathString = EgovProperties.getProperty("Globals.fileStorePath");

		File srcFile = new File(storePathString,FilenameUtils.getName(file));
		if (srcFile.exists() && srcFile.isFile()) {
			Source source = new DOMSource(document);
			Result result = new StreamResult(srcFile);
			TransformerFactory factory = TransformerFactory.newInstance();
			try {
				factory.setFeature(EgovXMLConstants.FEATURE_SECURE_PROCESSING, true);
				factory.setAttribute(ACCESS_EXTERNAL_DTD, "");
				factory.setAttribute(ACCESS_EXTERNAL_STYLESHEET, "");
				Transformer transformer = factory.newTransformer();
				transformer.setOutputProperty(OutputKeys.INDENT, "yes");
				transformer.setOutputProperty(OutputKeys.METHOD, "xml");
				transformer.setOutputProperty(OutputKeys.INDENT, "yes");
				transformer.transform(source, result);
			} catch (TransformerException e) {
				throw new BaseRuntimeException(e);
			}
			retVal = true;
		}

		return retVal;
	}

}
