package egovframework.com.test;

import java.lang.reflect.Field;

import org.springframework.context.support.ClassPathXmlApplicationContext;
import org.springframework.validation.Errors;
import org.springmodules.validation.commons.DefaultBeanValidator;

/**
 * 컨트롤러를 직접 생성해 호출하는 단위 테스트용 도우미.
 * <p>
 * 컨트롤러는 beanValidator.validate(...) 로 입력값을 검증하므로(Spring Modules Validation),
 * 스프링 컨테이너 없이 만든 컨트롤러에는 검증기를 넣어 줘야 한다.
 * 여기서 넣는 검증기는 아무 규칙도 적용하지 않는다. validator XML 규칙 자체는
 * egovframework.com.cmm.validator.EgovValidatorRulesTest 가 확인한다.
 * </p>
 */
public final class EgovTestValidators {

	private EgovTestValidators() {
	}

	private static DefaultBeanValidator xmlValidator;

	/** 컨트롤러의 beanValidator 필드에 validator XML 규칙을 그대로 쓰는 검증기를 넣고 그 컨트롤러를 돌려준다. */
	public static synchronized <T> T xmlRules(T controller) {
		if (xmlValidator == null) {
			xmlValidator = new ClassPathXmlApplicationContext("classpath:/egovframework/spring/com/context-validator.xml")
					.getBean("beanValidator", DefaultBeanValidator.class);
		}
		return inject(controller, xmlValidator);
	}

	/** 컨트롤러의 beanValidator 필드에 규칙 없는 검증기를 넣고 그 컨트롤러를 돌려준다. */
	public static <T> T noOp(T controller) {
		return inject(controller, new DefaultBeanValidator() {
			@Override
			public void validate(Object target, Errors errors) {
				// 단위 테스트에서는 입력 규칙을 적용하지 않는다
			}
		});
	}

	private static <T> T inject(T controller, DefaultBeanValidator validator) {
		for (Class<?> type = controller.getClass(); type != null; type = type.getSuperclass()) {
			try {
				Field field = type.getDeclaredField("beanValidator");
				field.setAccessible(true);
				field.set(controller, validator);
				return controller;
			} catch (NoSuchFieldException e) {
				continue;
			} catch (IllegalAccessException e) {
				throw new IllegalStateException(e);
			}
		}
		throw new IllegalStateException("beanValidator 필드가 없습니다: " + controller.getClass().getName());
	}
}
