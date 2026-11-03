/**
 * Test double for the Anthropic Messages API. Replies with a fixed status and
 * body, or throws a CalloutException, and counts the calls it served.
 */
@IsTest
public class ClaudeCalloutMock implements HttpCalloutMock {
    public Integer status;
    public String body;
    public Boolean throwError = false;
    public Integer calls = 0;
    public HttpRequest lastRequest;

    public ClaudeCalloutMock(Integer status, String body) {
        this.status = status;
        this.body = body;
    }

    /** A 200 reply whose text block holds `jsonText`, with a thinking block first like the real API. */
    public static ClaudeCalloutMock reply(String jsonText) {
        return new ClaudeCalloutMock(200, envelope(jsonText, 'end_turn'));
    }

    public static ClaudeCalloutMock scored(Integer score, String rating, Decimal confidence) {
        return reply(JSON.serialize(new Map<String, Object>{
            'score' => score,
            'rating' => rating,
            'summary' => 'Test summary for a ' + rating + ' lead.',
            'next_step' => 'Test next step.',
            'confidence' => confidence
        }));
    }

    public static String envelope(String text, String stopReason) {
        return JSON.serialize(new Map<String, Object>{
            'id' => 'msg_test',
            'type' => 'message',
            'role' => 'assistant',
            'model' => 'claude-sonnet-5-5',
            'stop_reason' => stopReason,
            'content' => new List<Object>{
                new Map<String, Object>{ 'type' => 'thinking', 'thinking' => '', 'signature' => 'sig' },
                new Map<String, Object>{ 'type' => 'text', 'text' => text }
            }
        });
    }

    public HttpResponse respond(HttpRequest req) {
        calls++;
        lastRequest = req;
        if (throwError) {
            throw new CalloutException('Read timed out');
        }
        HttpResponse res = new HttpResponse();
        res.setStatusCode(status);
        res.setHeader('content-type', 'application/json');
        res.setBody(body);
        return res;
    }
}
