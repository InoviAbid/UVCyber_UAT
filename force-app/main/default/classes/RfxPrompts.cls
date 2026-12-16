/**
 * Runs a Prompt Builder template from Apex and returns the generated text.
 * ConnectApi.EinsteinLLM cannot run in Apex tests, so tests set RfxPrompts.stub.
 * The running user needs the Prompt Template User permission (EinsteinGPTPromptTemplateUser).
 */
public with sharing class RfxPrompts {
    public interface Generator {
        String generate(String templateDevName, Map<String, String> inputs);
    }

    public interface RawGenerator {
        String generate(String prompt);
    }

    @TestVisible
    private static Generator stub;

    @TestVisible
    private static RawGenerator rawStub;

    public class PromptException extends Exception {
    }

    /** inputs: template input API name (e.g. 'Sheet_Data') -> value. */
    public static String generate(String templateDevName, Map<String, String> inputs) {
        if (stub != null) {
            return stub.generate(templateDevName, inputs);
        }
        return callEinstein(templateDevName, inputs);
    }

    private static String callEinstein(String templateDevName, Map<String, String> inputs) {
        return textOf(templateDevName, ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate(templateDevName, buildRequest(inputs)));
    }

    @TestVisible
    private static ConnectApi.EinsteinPromptTemplateGenerationsInput buildRequest(Map<String, String> inputs) {
        ConnectApi.EinsteinPromptTemplateGenerationsInput req = new ConnectApi.EinsteinPromptTemplateGenerationsInput();
        req.isPreview = false;
        Map<String, ConnectApi.WrappedValue> params = new Map<String, ConnectApi.WrappedValue>();
        for (String name : inputs.keySet()) {
            ConnectApi.WrappedValue v = new ConnectApi.WrappedValue();
            v.value = inputs.get(name);
            params.put('Input:' + name, v);
        }
        req.inputParams = params;
        req.additionalConfig = new ConnectApi.EinsteinLlmAdditionalConfigInput();
        req.additionalConfig.applicationName = 'PromptTemplateGenerationsInvocable';
        return req;
    }

    @TestVisible
    private static String textOf(String templateDevName, ConnectApi.EinsteinPromptTemplateGenerationsRepresentation res) {
        if (res == null || res.generations == null || res.generations.isEmpty()) {
            throw new PromptException('The prompt template ' + templateDevName + ' returned no text.');
        }
        return res.generations[0].text;
    }

    /** The JSON object in a model reply: strips markdown fences and any text around the object. */
    public static Map<String, Object> jsonObject(String reply) {
        if (String.isBlank(reply)) {
            throw new PromptException('The model returned an empty reply.');
        }
        Integer a = reply.indexOf('{');
        Integer b = reply.lastIndexOf('}');
        if (a < 0 || b < a) {
            throw new PromptException('The model reply has no JSON object: ' + reply.abbreviate(300));
        }
        try {
            return (Map<String, Object>) JSON.deserializeUntyped(reply.substring(a, b + 1));
        } catch (Exception e) {
            throw new PromptException('The model reply is not valid JSON: ' + e.getMessage() + ' Reply: ' + reply.abbreviate(300));
        }
    }

    /**
     * The JSON array in a model reply: strips markdown fences and any text around the array.
     * Returns an empty list for "[]"; throws when there is no parseable array.
     */
    public static List<Object> jsonArray(String reply) {
        if (String.isBlank(reply)) {
            throw new PromptException('The model returned an empty reply.');
        }
        Integer a = reply.indexOf('[');
        Integer b = reply.lastIndexOf(']');
        if (a < 0 || b < a) {
            throw new PromptException('The model reply has no JSON array: ' + reply.abbreviate(300));
        }
        try {
            return (List<Object>) JSON.deserializeUntyped(reply.substring(a, b + 1));
        } catch (Exception e) {
            throw new PromptException('The model reply is not valid JSON: ' + e.getMessage() + ' Reply: ' + reply.abbreviate(300));
        }
    }

    /** Sends a plain prompt to the default model (no template) and returns the generated text. */
    public static String generateRaw(String prompt) {
        if (rawStub != null) {
            return rawStub.generate(prompt);
        }
        if (Test.isRunningTest()) {
            throw new PromptException('No model in tests: set RfxPrompts.rawStub.');
        }
        return rawTextOf(JSON.serialize(new aiplatform.ModelsAPI().createGenerations(rawRequest(prompt))));
    }

    @TestVisible
    private static aiplatform.ModelsAPI.createGenerations_Request rawRequest(String prompt) {
        aiplatform.ModelsAPI.createGenerations_Request req = new aiplatform.ModelsAPI.createGenerations_Request();
        req.modelName = 'sfdc_ai__DefaultGPT4Omni';
        aiplatform.ModelsAPI_GenerationRequest body = new aiplatform.ModelsAPI_GenerationRequest();
        body.prompt = prompt;
        req.body = body;
        return req;
    }

    /** generatedText from the serialized ModelsAPI response; throws when missing or blank. */
    @TestVisible
    private static String rawTextOf(String responseJson) {
        String text;
        try {
            Map<String, Object> m = (Map<String, Object>) JSON.deserializeUntyped(responseJson);
            Map<String, Object> gen = (Map<String, Object>) ((Map<String, Object>) m.get('Code200')).get('generation');
            text = (String) gen.get('generatedText');
        } catch (Exception e) {
            throw new PromptException('The model returned an unreadable response: ' + e.getMessage());
        }
        if (String.isBlank(text)) {
            throw new PromptException('The model returned no text.');
        }
        return text;
    }}