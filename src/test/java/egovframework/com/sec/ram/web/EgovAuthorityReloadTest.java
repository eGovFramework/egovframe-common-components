package egovframework.com.sec.ram.web;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.lang.reflect.Proxy;
import java.util.LinkedHashMap;
import java.util.stream.Stream;

import org.egovframe.rte.fdl.security.bean.EgovReloadableFilterInvocationSecurityMetadataSource;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.ui.ExtendedModelMap;
import org.springframework.ui.ModelMap;
import org.springframework.validation.BeanPropertyBindingResult;
import org.springframework.web.servlet.mvc.support.RedirectAttributesModelMap;

import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.sec.drm.service.DeptAuthor;
import egovframework.com.sec.drm.service.EgovDeptAuthorService;
import egovframework.com.sec.drm.web.EgovDeptAuthorController;
import egovframework.com.sec.ram.service.AuthorManage;
import egovframework.com.sec.ram.service.AuthorRoleManage;
import egovframework.com.sec.ram.service.EgovAuthorManageService;
import egovframework.com.sec.ram.service.EgovAuthorRoleManageService;
import egovframework.com.sec.rgm.service.AuthorGroup;
import egovframework.com.sec.rgm.service.EgovAuthorGroupService;
import egovframework.com.sec.rgm.web.EgovAuthorGroupController;
import egovframework.com.sec.rmt.service.EgovRoleManageService;
import egovframework.com.sec.rmt.service.RoleManage;
import egovframework.com.sec.rmt.service.RoleManageVO;
import egovframework.com.sec.rmt.web.EgovRoleManageController;

/**
 * 관리 화면에서 저장한 권한 변경이 서버를 다시 시작하지 않아도 판정에 쓰이는지 확인한다.
 * (globals.properties 의 Globals.Auth = security 기준)
 */
class EgovAuthorityReloadTest {

	@FunctionalInterface
	private interface Change {
		void run(EgovAuthorityReloadTest test) throws Exception;
	}

	/** 저장된 변경 수. 서비스를 호출할 때마다 늘어난다. */
	private int saved;
	/** 마지막 재적재 때 읽은 변경 수 */
	private int applied;

	private EgovAuthorityReloader reloader;

	@BeforeEach
	void setUp() {
		reloader = new EgovAuthorityReloader();
		ReflectionTestUtils.setField(reloader, "egovReloadableFilterInvocationSecurityMetadataSource",
				new EgovReloadableFilterInvocationSecurityMetadataSource(new LinkedHashMap<>()) {
					@Override
					public void reload() {
						applied = saved;
					}
				});
	}

	static Stream<Arguments> changes() {
		return Stream.of(
				change("권한별 롤 저장", 1, t -> t.controller(new EgovAuthorRoleController(), "egovAuthorRoleManageService",
						EgovAuthorRoleManageService.class)
						.insertAuthorRole("ROLE_USER", "web-000001", "Y", null, new AuthorRoleManage(), new ModelMap())),
				change("사용자 권한 저장", 1, t -> t.controller(new EgovAuthorGroupController(), "egovAuthorGroupService",
						EgovAuthorGroupService.class)
						.insertAuthorGroup("USER1", "ROLE_USER", "Y", "USR01", new AuthorGroup(), new ModelMap())),
				change("사용자 권한 삭제", 1, t -> t.controller(new EgovAuthorGroupController(), "egovAuthorGroupService",
						EgovAuthorGroupService.class).deleteAuthorGroup("USER1", new AuthorGroup(), new ModelMap())),
				change("부서 권한 저장", 1, t -> t.controller(new EgovDeptAuthorController(), "egovDeptAuthorService",
						EgovDeptAuthorService.class)
						.insertDeptAuthor("USER1", "ROLE_USER", "Y", new DeptAuthor(), new ModelMap())),
				change("부서 권한 삭제", 1, t -> t.controller(new EgovDeptAuthorController(), "egovDeptAuthorService",
						EgovDeptAuthorService.class).deleteDeptAuthor("USER1", new DeptAuthor(), new ModelMap())),
				change("롤 수정", 1, t -> {
					RoleManage role = new RoleManage();
					t.roleController().updateRole(role, new BeanPropertyBindingResult(role, "roleManage"),
							new RoleManageVO(), new ModelMap());
				}),
				change("롤 삭제", 1, t -> t.roleController().deleteRole(new RoleManage(), new ModelMap())),
				change("롤 목록 삭제", 2, t -> t.roleController().deleteRoleList("web-000001;web-000002", new RoleManage(),
						new ExtendedModelMap())),
				change("권한 삭제", 1, t -> t.authorController().deleteAuthor(new AuthorManage(), new ExtendedModelMap(),
						new RedirectAttributesModelMap())),
				change("권한 목록 삭제", 2, t -> t.authorController().deleteAuthorList("ROLE_A;ROLE_B", new AuthorManage(),
						new ExtendedModelMap(), new RedirectAttributesModelMap())));
	}

	@ParameterizedTest(name = "{0}")
	@MethodSource("changes")
	void appliesSavedChangeWithoutRestart(String name, int count, Change change) throws Exception {
		change.run(this);

		assertEquals(count, saved, "저장된 변경 수");
		assertEquals(saved, applied, "마지막 변경까지 저장한 뒤 다시 읽어야 한다.");
	}

	private static Arguments change(String name, int count, Change change) {
		return Arguments.of(name, count, change);
	}

	private EgovRoleManageController roleController() {
		return controller(new EgovRoleManageController(), "egovRoleManageService", EgovRoleManageService.class);
	}

	private EgovAuthorManageController authorController() {
		return controller(new EgovAuthorManageController(), "egovAuthorManageService", EgovAuthorManageService.class);
	}

	private <T> T controller(T controller, String serviceField, Class<?> serviceType) {
		Object service = Proxy.newProxyInstance(getClass().getClassLoader(), new Class<?>[] { serviceType },
				(proxy, method, args) -> {
					saved++;
					return null;
				});
		ReflectionTestUtils.setField(controller, serviceField, service);
		ReflectionTestUtils.setField(controller, "egovAuthorityReloader", reloader);
		ReflectionTestUtils.setField(controller, "egovMessageSource", new EgovMessageSource() {
			@Override
			public String getMessage(String code) {
				return code;
			}
		});
		return controller;
	}

}
