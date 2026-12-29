package egovframework.com.cmm.validator;

import static org.junit.jupiter.api.Assertions.assertTrue;

import java.beans.Introspector;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import java.util.stream.Stream;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.springframework.beans.BeanUtils;
import org.springframework.context.support.ClassPathXmlApplicationContext;
import org.springframework.validation.BeanPropertyBindingResult;
import org.springmodules.validation.commons.DefaultBeanValidator;

/**
 * Spring Modules Validation(validator XML) 구성이 컨트롤러의 검증 호출과 맞는지 확인한다.
 * <p>
 * DefaultBeanValidator 는 검증 대상 객체의 클래스명(첫 글자 소문자)으로 폼을 찾고, 폼이 없으면 아무 검증도 하지 않는다.
 * 그래서 컨트롤러가 beanValidator.validate(...) 에 넘기는 클래스마다 같은 이름의 폼이 있는지,
 * 그 폼으로 빈 객체를 검증했을 때 예외 없이 끝나는지를 본다.
 * </p>
 */
class EgovValidatorRulesTest {

	private static final Path JAVA_ROOT = Paths.get("src/main/java");
	private static final Path VALIDATOR_ROOT = Paths.get("src/main/resources/egovframework/validator");
	private static final Pattern VALIDATE_CALL = Pattern.compile("beanValidator\\.validate\\((\\w+)\\s*,");
	private static final Pattern FORM = Pattern.compile("<form\\s+name=\"([^\"]+)\"\\s*>(.*?)</form>", Pattern.DOTALL);
	private static final Pattern FIELD = Pattern.compile("<field\\s+property=\"([^\"]+)\"");

	/** 입력 규칙이 없어 폼을 두지 않은 클래스(검증 호출은 있으나 건너뛰는 것이 맞는 경우) */
	private static final List<String> NO_RULES = java.util.Arrays.asList("ComDefaultVO", "DeptManageVO");

	/**
	 * 비교 기준 validator XML 에 원래부터 있는 불일치(화면 표시용 입력 이름이 폼 필드로 등록됨).
	 * commons-validator 가 해당 규칙만 건너뛰므로 기준 XML 을 고치지 않고 그대로 둔다.
	 */
	private static final List<String> KNOWN_NON_PROPERTY_FIELDS = java.util.Arrays.asList("RwardManage.sanctnDtNm");

	private static ClassPathXmlApplicationContext context;
	private static DefaultBeanValidator beanValidator;

	@BeforeAll
	static void loadValidator() {
		context = new ClassPathXmlApplicationContext("classpath:/egovframework/spring/com/context-validator.xml");
		beanValidator = context.getBean("beanValidator", DefaultBeanValidator.class);
	}

	@AfterAll
	static void close() {
		if (context != null) {
			context.close();
		}
	}

	@Test
	void everyValidatedClassHasForm() throws Exception {
		Map<String, String> forms = forms();
		List<String> missing = new ArrayList<String>();
		for (Map.Entry<String, Class<?>> e : validatedClasses().entrySet()) {
			Class<?> type = e.getValue();
			if (NO_RULES.contains(type.getSimpleName())) {
				continue;
			}
			if (!forms.containsKey(Introspector.decapitalize(type.getSimpleName()))) {
				missing.add(type.getSimpleName() + " (" + e.getKey() + ")");
			}
		}
		assertTrue(missing.isEmpty(), "validator XML 에 폼이 없는 검증 대상: " + missing);
	}

	@Test
	void formFieldsAreReadablePropertiesAndValidationRuns() throws Exception {
		Map<String, String> forms = forms();
		List<String> problems = new ArrayList<String>();
		for (Class<?> type : validatedClasses().values().stream().distinct().collect(Collectors.toList())) {
			String formName = Introspector.decapitalize(type.getSimpleName());
			String body = forms.get(formName);
			if (body == null) {
				continue;
			}
			Matcher m = FIELD.matcher(body);
			while (m.find()) {
				if (KNOWN_NON_PROPERTY_FIELDS.contains(type.getSimpleName() + "." + m.group(1))) {
					continue;
				}
				if (BeanUtils.getPropertyDescriptor(type, m.group(1)) == null
						|| BeanUtils.getPropertyDescriptor(type, m.group(1)).getReadMethod() == null) {
					problems.add(type.getSimpleName() + "." + m.group(1) + " : 폼 필드에 해당하는 속성이 없음");
				}
			}
			try {
				Object target = BeanUtils.instantiateClass(type);
				beanValidator.validate(target, new BeanPropertyBindingResult(target, formName));
			} catch (RuntimeException ex) {
				problems.add(type.getSimpleName() + " : 검증 중 예외 " + ex);
			}
		}
		assertTrue(problems.isEmpty(), String.join(System.lineSeparator(), problems));
	}

	/** 폼 이름 → 폼 본문 (주석 제외) */
	private static Map<String, String> forms() throws IOException {
		Map<String, String> forms = new LinkedHashMap<String, String>();
		try (Stream<Path> paths = Files.walk(VALIDATOR_ROOT)) {
			for (Path path : paths.filter(p -> p.toString().endsWith(".xml")).collect(Collectors.toList())) {
				String xml = read(path).replaceAll("(?s)<!--.*?-->", "");
				Matcher m = FORM.matcher(xml);
				while (m.find()) {
					forms.put(m.group(1), m.group(2));
				}
			}
		}
		return forms;
	}

	/** "컨트롤러.변수" → 검증 대상 클래스 */
	private static Map<String, Class<?>> validatedClasses() throws Exception {
		Map<String, Class<?>> result = new TreeMap<String, Class<?>>();
		List<Path> sources;
		try (Stream<Path> paths = Files.walk(JAVA_ROOT)) {
			sources = paths.filter(p -> p.toString().endsWith("Controller.java")).collect(Collectors.toList());
		}
		for (Path source : sources) {
			String code = read(source).replaceAll("(?s)/\\*.*?\\*/", "").replaceAll("(?m)//.*$", "");
			Matcher m = VALIDATE_CALL.matcher(code);
			while (m.find()) {
				String variable = m.group(1);
				String before = code.substring(0, m.start());
				Matcher decl = Pattern.compile("\\b([A-Z]\\w*)\\s+" + variable + "\\b").matcher(before);
				String typeName = null;
				while (decl.find()) {
					typeName = decl.group(1);
				}
				assertTrue(typeName != null, source + " : " + variable + " 의 타입을 찾지 못함");
				result.put(source.getFileName() + "." + variable + ":" + typeName, resolve(code, source, typeName));
			}
		}
		assertTrue(result.size() > 100, "검증 호출을 충분히 찾지 못함: " + result.size());
		return result;
	}

	private static Class<?> resolve(String code, Path source, String simpleName) throws ClassNotFoundException {
		Matcher imp = Pattern.compile("import\\s+([\\w.]+\\." + simpleName + ");").matcher(code);
		if (imp.find()) {
			return Class.forName(imp.group(1));
		}
		Matcher pkg = Pattern.compile("package\\s+([\\w.]+);").matcher(code);
		assertTrue(pkg.find(), source + " : package 선언 없음");
		return Class.forName(pkg.group(1) + "." + simpleName);
	}

	private static String read(Path path) throws IOException {
		return new String(Files.readAllBytes(path), StandardCharsets.UTF_8);
	}
}
