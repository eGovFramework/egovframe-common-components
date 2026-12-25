import unittest

from inference_metrics import collect


class InferenceMetrics(unittest.TestCase):
    def test_single_llama_model_can_receive_unlabelled_server_counters(self):
        items = [dict(id='live', meta=dict(n_params=8030261248, n_ctx_train=131072))]
        metrics = {'/metrics': '''# HELP llamacpp:prompt_tokens_total prompt tokens
llamacpp:prompt_tokens_total 42
llamacpp:tokens_predicted_total 3.5e1
llamacpp:predicted_tokens_seconds 18.25
llamacpp:requests_processing 0
llamacpp:prompt_tokens_seconds 999
'''}
        self.assertEqual(collect(['old', 'live'], items, metrics.__getitem__), {
            'live': dict(source='llama.cpp', parameters='8.03B', context=131072,
                         input=42, output=35, tps=18.25, active=0)})

    def test_vllm_engines_are_aggregated_only_for_matching_model(self):
        items = [dict(id='org/a', owned_by='vllm', max_model_len=8192), dict(id='b')]
        metrics = {'/metrics': '''vllm:prompt_tokens_total 300
vllm:prompt_tokens_total{model_name="b"} 120
vllm:prompt_tokens_total{engine="0",model_name="org/a"} 80.0
vllm:prompt_tokens_total{engine="1",model_name="org/a"} 100
vllm:generation_tokens_total{model_name="org/a"} 15
vllm:avg_generation_throughput_toks_per_s{model_name="org/a"} 6.25
vllm:num_requests_running{model_name="org/a"} 2
vllm:num_requests_running{model_name="other"} 1
'''}
        self.assertEqual(collect(['org/a'], items, metrics.__getitem__), {
            'org/a': dict(source='vLLM', context=8192, input=180, output=15, tps=6.25, active=2)})

    def test_server_scope_is_not_the_registered_subset(self):
        items = [dict(id='a', owned_by='llamacpp'), dict(id='b')]
        self.assertEqual(collect(['a'], items, lambda path: 'llamacpp:tokens_predicted_total 12'), {})

    def test_malformed_or_foreign_series_do_not_become_server_totals(self):
        text = '''vllm:prompt_tokens_total{model_name="other"} 555
vllm:prompt_tokens_total{model_name="bad id"} 555
vllm:prompt_tokens_total{model_name="other",model="a"} 555
vllm:generation_tokens_total -1
vllm:generation_tokens_total{bad} 4
vllm:generation_tokens_total 1e99
vllm:num_requests_running 2.5
vllm:avg_generation_throughput_toks_per_s NaN
vllm:avg_generation_throughput_toks_per_s 1e999
'''
        self.assertEqual(collect(['a'], [dict(id='a', owned_by='vllm')], lambda path: text), {})

    def test_ollama_loaded_inventory_is_distinct_from_available_models(self):
        data = {'/api/ps': dict(models=[dict(name='a:latest', size=6000000000, size_vram=1,
                                             context_length=4096, details=dict(parameter_size='7.6B',
                                             quantization_level='Q4_K_M')), dict(name='other')])}
        self.assertEqual(collect(['a:latest', 'cold'], [dict(id='cold')], data.__getitem__), {
            'a:latest': dict(source='Ollama', loaded=True, context=4096, parameters='7.6B',
                             quantization='Q4_K_M', memory=6000000000),
            'cold': dict(source='Ollama', loaded=False)})

    def test_unavailable_and_incomplete_inventory_are_not_empty_inventory(self):
        for value in ({}, {'models': [None, {'name': []}]}):
            self.assertEqual(collect(['a'], [dict(id='a')], lambda path: value), {})
        self.assertEqual(collect(['a'], [dict(id='a')], lambda path: {'models': []}), {
            'a': dict(source='Ollama', loaded=False)})

    def test_studio_instance_alias_and_loaded_context(self):
        data = {'/api/v1/models': {'models': [
            dict(key='org/model', params_string='3B', quantization=dict(name='Q8_0'),
                 max_context_length=32768, loaded_instances=[dict(id='alias', config=dict(context_length=4096))]),
            dict(key='cold', loaded_instances=[], size_bytes=12345)]}}
        self.assertEqual(collect(['alias', 'cold'], [dict(id='alias', owned_by='lmstudio')], data.__getitem__), {
            'alias': dict(source='LM Studio', loaded=True, context=4096, parameters='3B', quantization='Q8_0'),
            'cold': dict(source='LM Studio', loaded=False)})

    def test_legacy_studio_state(self):
        data = {'/api/v0/models': {'data': [dict(id='a', state='not-loaded', quantization='4bit'),
                                           dict(id='b', state='loaded', loaded_context_length=2048)]}}
        self.assertEqual(collect(['a', 'b'], [dict(id='a')], data.get), {
            'a': dict(source='LM Studio', loaded=False, quantization='4bit'),
            'b': dict(source='LM Studio', loaded=True, context=2048)})

    def test_reject_untrusted_strings_and_invalid_numbers(self):
        items = [dict(id='a', meta=dict(n_params=True, n_ctx_train=-1), quantization='Q4\nprivate')]
        data = {'/api/ps': {'models': [dict(name='a', size=2**63, context_length=False,
                                           details=dict(quantization_level='../private', parameter_size='secret'))]}}
        self.assertEqual(collect(['a'], items, data.get), {'a': dict(source='Ollama', loaded=True)})
