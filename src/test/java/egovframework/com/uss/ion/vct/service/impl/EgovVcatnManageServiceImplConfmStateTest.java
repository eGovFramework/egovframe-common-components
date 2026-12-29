package egovframework.com.uss.ion.vct.service.impl;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.lang.reflect.Field;
import java.lang.reflect.Proxy;
import java.util.List;

import org.egovframe.rte.fdl.cmmn.exception.EgovBizException;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.uss.ion.ism.service.EgovInfrmlSanctnService;
import egovframework.com.uss.ion.ism.service.InfrmlSanctn;
import egovframework.com.uss.ion.vct.service.VcatnManageVO;

/**
 * 이미 승인·반려된 휴가신청을 다시 처리하지 않는지 확인한다.
 *
 * 반려는 사용한 연차를 돌려준다. 저장된 상태를 보지 않으면 같은 반려가 두 번 들어올 때
 * 연차도 두 번 돌아간다.
 */
class EgovVcatnManageServiceImplConfmStateTest {

	private static final String SANCTNER = "USRCNFRM_00000000001";
	private static final String APPLCNT = "USRCNFRM_00000000002";

	/** 휴가신청 상태와 개인연차를 메모리에 보관하는 스텁. */
	private static final class StubDAO extends VcatnManageDAO {
		private String confmAt = "A";
		private double use;
		private double remndr;

		StubDAO(double use, double remndr) {
			this.use = use;
			this.remndr = remndr;
		}

		@Override
		public VcatnManageVO selectVcatnManage(VcatnManageVO vcatnManageVO) {
			VcatnManageVO stored = new VcatnManageVO();
			stored.setSanctnerId(SANCTNER);
			stored.setConfmAt(confmAt);
			return stored;
		}

		@Override
		public void updtVcatnManageConfm(VcatnManageVO vcatnManageVO) {
			confmAt = vcatnManageVO.getConfmAt();
		}

		@Override
		public VcatnManageVO selectIndvdlYrycManage(VcatnManageVO vcatnManageVO) {
			VcatnManageVO yryc = new VcatnManageVO();
			yryc.setUseYrycCo(use);
			yryc.setRemndrYrycCo(remndr);
			return yryc;
		}

		@Override
		public void updtIndvdlYrycManage(VcatnManageVO vcatnManageVO) {
			use = vcatnManageVO.getUseYrycCo();
			remndr = vcatnManageVO.getRemndrYrycCo();
		}
	}

	private static EgovInfrmlSanctnService stubSanctnService() {
		return (EgovInfrmlSanctnService) Proxy.newProxyInstance(
				EgovInfrmlSanctnService.class.getClassLoader(),
				new Class<?>[] { EgovInfrmlSanctnService.class },
				(proxy, method, args) -> {
					InfrmlSanctn infrmlSanctn = new InfrmlSanctn();
					infrmlSanctn.setSanctnDt("20260907");
					infrmlSanctn.setConfmAt("updateInfrmlSanctnReturn".equals(method.getName()) ? "R" : "C");
					return infrmlSanctn;
				});
	}

	private static void setField(Object target, String name, Object value) throws Exception {
		Field field = EgovVcatnManageServiceImpl.class.getDeclaredField(name);
		field.setAccessible(true);
		field.set(target, value);
	}

	private static EgovVcatnManageServiceImpl serviceWith(StubDAO dao) throws Exception {
		EgovVcatnManageServiceImpl service = new EgovVcatnManageServiceImpl();
		setField(service, "vcatnManageDAO", dao);
		setField(service, "infrmlSanctnService", stubSanctnService());
		return service;
	}

	/** 승인 화면이 보내는 값. 처리 중에 VO 가 바뀌므로 요청마다 새로 만든다. */
	private static VcatnManageVO request(String confmAt, String vcatnSe, String bgnde, String endde) {
		VcatnManageVO vo = new VcatnManageVO();
		vo.setApplcntId(APPLCNT);
		vo.setVcatnSe(vcatnSe);
		vo.setBgnde(bgnde);
		vo.setEndde(endde);
		vo.setConfmAt(confmAt);
		return vo;
	}

	@BeforeEach
	void bindSanctner() {
		LoginVO login = new LoginVO();
		login.setUniqId(SANCTNER);
		new EgovUserDetailsHelper().setEgovUserDetailsService(new EgovUserDetailsService() {
			@Override
			public Object getAuthenticatedUser() {
				return login;
			}

			@Override
			public List<String> getAuthorities() {
				return List.of();
			}

			@Override
			public Boolean isAuthenticated() {
				return Boolean.TRUE;
			}
		});
	}

	@Test
	void returningTwiceGivesTheDaysBackOnce() throws Exception {
		// 2026-09-07(월) ~ 2026-09-11(금), 연차 5일
		StubDAO dao = new StubDAO(8, 7);
		EgovVcatnManageServiceImpl service = serviceWith(dao);

		service.updtVcatnManageConfm(request("R", "01", "20260907", "20260911"));
		assertEquals(3, dao.use);
		assertEquals(12, dao.remndr);

		assertThrows(EgovBizException.class,
				() -> service.updtVcatnManageConfm(request("R", "01", "20260907", "20260911")));
		assertEquals(3, dao.use);
		assertEquals(12, dao.remndr);
	}

	@Test
	void returningAHalfDayTwiceGivesItBackOnce() throws Exception {
		StubDAO dao = new StubDAO(3.5, 6.5);
		EgovVcatnManageServiceImpl service = serviceWith(dao);

		service.updtVcatnManageConfm(request("R", "02", "20260907", "20260907"));
		assertThrows(EgovBizException.class,
				() -> service.updtVcatnManageConfm(request("R", "02", "20260907", "20260907")));

		assertEquals(3, dao.use);
		assertEquals(7, dao.remndr);
	}

	@Test
	void approvedRequestIsNotReturnedFromAStaleScreen() throws Exception {
		StubDAO dao = new StubDAO(8, 7);
		EgovVcatnManageServiceImpl service = serviceWith(dao);

		service.updtVcatnManageConfm(request("C", "01", "20260907", "20260911"));
		assertThrows(EgovBizException.class,
				() -> service.updtVcatnManageConfm(request("R", "01", "20260907", "20260911")));

		assertEquals("C", dao.confmAt);
		assertEquals(8, dao.use);
		assertEquals(7, dao.remndr);
	}
}
