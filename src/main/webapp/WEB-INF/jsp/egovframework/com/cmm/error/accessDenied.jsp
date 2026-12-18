<%@ page contentType="text/html; charset=utf-8" pageEncoding="utf-8"%>
<%@ taglib prefix="c" uri="http://java.sun.com/jsp/jstl/core" %>
<%@ taglib uri="http://java.sun.com/jsp/jstl/functions" prefix="fn" %>
<%@ taglib prefix="spring" uri="http://www.springframework.org/tags" %>
<%-- 컨트롤러가 이 화면을 직접 반환하는 경우에도 403 으로 응답 (c:import 로 포함된 경우는 바깥 화면이 깨지지 않도록 제외) --%>
<% if (request.getAttribute(RequestDispatcher.INCLUDE_REQUEST_URI) == null) { response.setStatus(HttpServletResponse.SC_FORBIDDEN); } %>
<%-- 사용이 중지된 커뮤니티·블로그의 게시판·글이면 권한 오류 대신 사용중지 안내를 보여 준다 --%>
<c:set var="closedCommunity" value='<%= request.getAttribute("exception") instanceof egovframework.com.cmm.exception.EgovClosedCommunityException %>' />
<c:set var="closedBlog" value='<%= request.getAttribute("exception") instanceof egovframework.com.cmm.exception.EgovClosedBlogException %>' />
<%-- 게시판관리 상세화면의 게시판주소로 들어왔다가 거부되면 [이전 페이지]가 그 상세화면으로 돌아가게 한다.
     상세화면은 POST 로 열려서 history.back() 으로는 돌아갈 수 없다. Referer 는 어디서 왔는지 판단하는 데만 쓰고 출력하지 않는다. --%>
<%
	String backBbsId = request.getParameter("bbsId");
	String backReferer = request.getHeader("Referer");
	boolean backToBbsDetail = false;
	if (backBbsId != null && backBbsId.matches("[A-Za-z0-9_]{1,30}") && backReferer != null) {
		int query = backReferer.indexOf('?');
		String refererPath = query < 0 ? backReferer : backReferer.substring(0, query);
		backToBbsDetail = refererPath.endsWith(request.getContextPath() + "/cop/bbs/selectBBSMasterDetail.do");
	}
	request.setAttribute("backToBbsDetail", backToBbsDetail);
%>
<c:set var="pageTitle"><spring:message code="comCmmErr.accessDenied.code"/></c:set><!-- 사용자접근권한 에러 -->
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<title><spring:message code="title.html"/></title>
<link href="<c:url value='/css/egovframework/com/com.css' />" rel="stylesheet" type="text/css" />

<script language="javascript">
function fncGoAfterErrorPage(){
    var backForm = document.getElementById("backToBbsDetailForm");
    if (backForm) {
        backForm.submit();
        return;
    }
    history.back(-2);
}
</script>
<script>
// 2026.04.22 추가
(function () {
  try {
    var topFrame = parent && parent.frames ? parent.frames["_top"] : null;
    if (!topFrame || !topFrame.document) return;
    // leftTimeInfo가 없으면(로그인 직후 미갱신 상태) 그때만 갱신
    var hasTimer = topFrame.document.getElementById("leftTimeInfo") !== null;
    if (!hasTimer) {
      topFrame.location.reload();
      // 왼쪽 메뉴도 로그인 직후 미갱신일 때만 새로 고친다(거부 때마다 새로 고치면 펼친 메뉴가 초기화된다)
      var leftFrame = parent && parent.frames ? parent.frames["_left"] : null;
      if (leftFrame) {
        leftFrame.location.reload();
      }
    }
  } catch (e) {
    // cross-frame 예외 무시
  }
})();
</script>

</head>
<body>
<div style="width: 1000px; margin: 50px auto 50px;">
	<p style="font-size: 18px; color: #000; margin-bottom: 10px; "><img src="<c:url value='/images/egovframework/com/cmm/er_logo.jpg' />" width="379" height="57" /></p>
	<div style="border: ppx solid #666; padding: 20px;">
		
		<c:if test="${not closedCommunity and not closedBlog}"><p style="color:red; margin-bottom: 8px; ">${pageTitle}<br /></p></c:if>

		<div class="boxType1" style="width: 700px;">
			<div class="box">
				<div class="error">
					<p class="title"><c:choose><c:when test="${closedCommunity}"><spring:message code="comCopCmy.commuMain.closed" /></c:when><c:when test="${closedBlog}"><spring:message code="comCopBbs.blogMain.closed" /></c:when><c:otherwise><spring:message code="comCmmErr.accessDenied.title" /></c:otherwise></c:choose></p><!-- 현재 페이지에 대한 접근권한이 없습니다! -->
					<c:if test="${not closedCommunity and not closedBlog}"><p class="cont mb20">${pageTitle}<br /></p></c:if>
					<span class="btn_style1 blue"><a href="javascript:fncGoAfterErrorPage();"><spring:message code="comCmmErr.button" /><!-- 이전 페이지 --></a></span>
				</div>
			</div>
		</div>
	</div>
</div>

<c:if test="${backToBbsDetail}">
<form id="backToBbsDetailForm" action="<c:url value='/cop/bbs/selectBBSMasterDetail.do' />" method="post">
	<c:if test="${not empty _csrf}"><input type="hidden" name="${_csrf.parameterName}" value="${_csrf.token}"/></c:if>
	<input type="hidden" name="bbsId" value="<c:out value='${param.bbsId}'/>" />
	<c:if test='${param.listAll == "Y"}'><input type="hidden" name="listAll" value="Y" /></c:if>
</form>
</c:if>

</body>
</html>