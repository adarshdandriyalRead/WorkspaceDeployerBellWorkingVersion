/**
 * Test HTTP mock that answers by method and endpoint fragment. Endpoints are URL-decoded before matching,
 * so a route can name SOQL text. A route with several responses hands them out in order and repeats the last.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
public class WD_HttpRouteMock implements HttpCalloutMock {
    final List<Route> routes = new List<Route>();
    /** @description Every request as "METHOD decoded-endpoint". */
    public List<String> calls = new List<String>();

    /**
     * @description Adds a route; the first matching route answers.
     * @param method HTTP method, or * for any
     * @param fragment Text the decoded endpoint must contain
     * @param status Status code
     * @param body Response body
     * @return This mock
     */
    public WD_HttpRouteMock route(String method, String fragment, Integer status, String body) {
        Route one = new Route();
        one.method = method;
        one.fragment = fragment;
        one.statuses.add(status);
        one.bodies.add(body);
        routes.add(one);
        return this;
    }

    /**
     * @description Adds another response to the last route.
     * @param status Status code
     * @param body Response body
     * @return This mock
     */
    public WD_HttpRouteMock andThen(Integer status, String body) {
        Route last = routes[routes.size() - 1];
        last.statuses.add(status);
        last.bodies.add(body);
        return this;
    }

    /**
     * @description Count of requests whose call line contains the text.
     * @param text Fragment
     * @return Matches
     */
    public Integer count(String text) {
        Integer n = 0;
        for (String call : calls) {
            if (call.contains(text)) {
                n++;
            }
        }
        return n;
    }

    /**
     * @description Canned HTTP.
     * @param req Request
     * @return Response
     */
    public HttpResponse respond(HttpRequest req) {
        String ep = EncodingUtil.urlDecode(req.getEndpoint() == null ? '' : req.getEndpoint(), 'UTF-8');
        calls.add(req.getMethod() + ' ' + ep);
        HttpResponse res = new HttpResponse();
        res.setHeader('Content-Type', 'application/json');
        for (Route one : routes) {
            if ((one.method == '*' || one.method == req.getMethod()) && ep.contains(one.fragment)) {
                Integer at = Math.min(one.used, one.statuses.size() - 1);
                one.used++;
                res.setStatusCode(one.statuses[at]);
                res.setBody(one.bodies[at] == null ? '' : one.bodies[at]);
                return res;
            }
        }
        res.setStatusCode(404);
        res.setBody('[{"message":"no route for ' + req.getMethod() + ' ' + ep.left(120) + '"}]');
        return res;
    }

    class Route {
        String method;
        String fragment;
        Integer used = 0;
        List<Integer> statuses = new List<Integer>();
        List<String> bodies = new List<String>();
    }
}