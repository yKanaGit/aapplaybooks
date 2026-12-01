#!/usr/bin/env python3
"""
Unit tests for setup-satellite-webhook.py
"""

import json
import unittest
from unittest.mock import Mock, patch, MagicMock
import sys
from pathlib import Path

# Import the module
sys.path.insert(0, str(Path(__file__).parent))
import importlib.util
spec = importlib.util.spec_from_file_location("setup_satellite_webhook", Path(__file__).parent / "setup-satellite-webhook.py")
setup_satellite_webhook = importlib.util.module_from_spec(spec)
spec.loader.exec_module(setup_satellite_webhook)
SatelliteWebhookSetup = setup_satellite_webhook.SatelliteWebhookSetup


class TestSatelliteWebhookSetup(unittest.TestCase):
    """Test cases for SatelliteWebhookSetup"""

    def setUp(self):
        """Set up test fixtures"""
        self.setup = SatelliteWebhookSetup(
            satellite_url='https://satellite.example.com',
            username='admin',
            password='password',
            webhook_token='test-token-12345',
            ansible1_ip='192.168.0.100',
            dry_run=False
        )

    def test_normalize_event_name_with_suffix(self):
        """Test event name normalization with suffix"""
        event_with_suffix = "actions.katello.content_view.promote_succeeded.event.foreman"
        normalized = self.setup._normalize_event_name(event_with_suffix)
        self.assertEqual(normalized, "actions.katello.content_view.promote_succeeded")

    def test_normalize_event_name_without_suffix(self):
        """Test event name normalization without suffix"""
        event_without_suffix = "actions.katello.content_view.promote_succeeded"
        normalized = self.setup._normalize_event_name(event_without_suffix)
        self.assertEqual(normalized, "actions.katello.content_view.promote_succeeded")

    def test_sanitize_for_log(self):
        """Test sanitization of sensitive data"""
        data = {
            'webhook': {
                'name': 'test',
                'http_headers': '{"Authorization":"Bearer secret-token"}'
            }
        }
        sanitized = self.setup._sanitize_for_log(data)
        self.assertEqual(sanitized['webhook']['http_headers'], '***REDACTED***')
        self.assertEqual(sanitized['webhook']['name'], 'test')

    @patch.object(SatelliteWebhookSetup, '_api_get')
    def test_get_organization_id_success(self, mock_get):
        """Test successful Organization ID retrieval"""
        mock_get.return_value = {
            'results': [{'id': 1, 'name': 'Default Organization'}]
        }
        org_id = self.setup.get_organization_id('Default Organization')
        self.assertEqual(org_id, 1)

    @patch.object(SatelliteWebhookSetup, '_api_get')
    def test_get_organization_id_not_found(self, mock_get):
        """Test Organization not found"""
        mock_get.return_value = {'results': []}
        with self.assertRaises(SystemExit):
            self.setup.get_organization_id('NonExistent')

    @patch.object(SatelliteWebhookSetup, '_api_get')
    def test_get_organization_id_multiple_found(self, mock_get):
        """Test multiple Organizations found"""
        mock_get.return_value = {
            'results': [
                {'id': 1, 'name': 'Org1'},
                {'id': 2, 'name': 'Org2'}
            ]
        }
        with self.assertRaises(SystemExit):
            self.setup.get_organization_id('Duplicate')

    @patch.object(SatelliteWebhookSetup, '_api_get')
    def test_get_webhook_template_exists(self, mock_get):
        """Test getting existing Webhook Template"""
        mock_get.side_effect = [
            {'results': [{'id': 100, 'name': 'Katello Promote JSON'}]},
            {
                'id': 100,
                'name': 'Katello Promote JSON',
                'template': 'erb content',
                'organizations': [{'id': 1}],
                'locations': [{'id': 2}]
            }
        ]
        template = self.setup.get_webhook_template('Katello Promote JSON')
        self.assertIsNotNone(template)
        self.assertEqual(template['id'], 100)

    @patch.object(SatelliteWebhookSetup, '_api_get')
    def test_get_webhook_template_not_found(self, mock_get):
        """Test Webhook Template not found"""
        mock_get.return_value = {'results': []}
        template = self.setup.get_webhook_template('NonExistent')
        self.assertIsNone(template)

    @patch.object(SatelliteWebhookSetup, '_api_get')
    def test_get_webhook_exists(self, mock_get):
        """Test getting existing Webhook"""
        mock_get.side_effect = [
            {'results': [{'id': 200, 'name': 'EDA-Content-View-Promote'}]},
            {
                'id': 200,
                'name': 'EDA-Content-View-Promote',
                'target_url': 'http://192.168.0.100:5000/endpoint',
                'event': 'actions.katello.content_view.promote_succeeded.event.foreman',
                'enabled': True
            }
        ]
        webhook = self.setup.get_webhook('EDA-Content-View-Promote')
        self.assertIsNotNone(webhook)
        self.assertEqual(webhook['id'], 200)

    @patch.object(SatelliteWebhookSetup, '_api_post')
    @patch.object(SatelliteWebhookSetup, 'get_webhook_template')
    def test_create_webhook_template(self, mock_get, mock_post):
        """Test creating new Webhook Template"""
        mock_get.return_value = None
        mock_post.return_value = {'id': 300}

        template_id = self.setup.create_or_update_webhook_template(
            template_body='erb content',
            org_id=1,
            location_id=2
        )
        self.assertEqual(template_id, 300)
        mock_post.assert_called_once()

    @patch.object(SatelliteWebhookSetup, '_api_put')
    @patch.object(SatelliteWebhookSetup, 'get_webhook_template')
    def test_update_webhook_template_on_diff(self, mock_get, mock_put):
        """Test updating Webhook Template when differences exist"""
        mock_get.return_value = {
            'id': 300,
            'name': 'Katello Promote JSON',
            'template': 'old erb content',
            'description': '',
            'snippet': False,
            'default': False,
            'locked': False,
            'organizations': [{'id': 1}],
            'locations': [{'id': 2}]
        }
        mock_put.return_value = {}

        template_id = self.setup.create_or_update_webhook_template(
            template_body='new erb content',
            org_id=1,
            location_id=2
        )
        self.assertEqual(template_id, 300)
        mock_put.assert_called_once()

    @patch.object(SatelliteWebhookSetup, '_api_put')
    @patch.object(SatelliteWebhookSetup, 'get_webhook_template')
    def test_skip_webhook_template_update_when_same(self, mock_get, mock_put):
        """Test skipping update when Webhook Template is identical"""
        erb_content = 'erb content'
        mock_get.return_value = {
            'id': 300,
            'name': 'Katello Promote JSON',
            'template': erb_content,
            'description': '',
            'snippet': False,
            'default': False,
            'locked': False,
            'organizations': [{'id': 1}],
            'locations': [{'id': 2}]
        }

        template_id = self.setup.create_or_update_webhook_template(
            template_body=erb_content,
            org_id=1,
            location_id=2
        )
        self.assertEqual(template_id, 300)
        mock_put.assert_not_called()

    @patch.object(SatelliteWebhookSetup, '_api_post')
    @patch.object(SatelliteWebhookSetup, 'get_webhook')
    def test_create_webhook(self, mock_get, mock_post):
        """Test creating new Webhook"""
        mock_get.return_value = None
        mock_post.return_value = {'id': 400}

        webhook_id = self.setup.create_or_update_webhook(template_id=100)
        self.assertEqual(webhook_id, 400)
        mock_post.assert_called_once()

        # Verify http_headers format
        call_args = mock_post.call_args[0][1]
        http_headers = call_args['webhook']['http_headers']
        self.assertIsInstance(http_headers, str)
        headers_dict = json.loads(http_headers)
        self.assertIn('Authorization', headers_dict)
        self.assertTrue(headers_dict['Authorization'].startswith('Bearer '))

    @patch.object(SatelliteWebhookSetup, '_api_put')
    @patch.object(SatelliteWebhookSetup, 'get_webhook')
    def test_update_webhook_on_url_diff(self, mock_get, mock_put):
        """Test updating Webhook when URL differs"""
        mock_get.return_value = {
            'id': 400,
            'name': 'EDA-Content-View-Promote',
            'target_url': 'http://192.168.0.99:5000/endpoint',  # Different IP
            'event': 'actions.katello.content_view.promote_succeeded.event.foreman',
            'http_method': 'POST',
            'http_content_type': 'application/json',
            'webhook_template': {'id': 100},
            'http_headers': '{"Authorization":"Bearer old-token"}',
            'enabled': True,
            'verify_ssl': True
        }
        mock_put.return_value = {}

        webhook_id = self.setup.create_or_update_webhook(template_id=100)
        self.assertEqual(webhook_id, 400)
        mock_put.assert_called_once()

    @patch.object(SatelliteWebhookSetup, '_api_put')
    @patch.object(SatelliteWebhookSetup, 'get_webhook')
    def test_skip_webhook_update_when_same(self, mock_get, mock_put):
        """Test skipping update when Webhook is identical"""
        mock_get.return_value = {
            'id': 400,
            'name': 'EDA-Content-View-Promote',
            'target_url': 'http://192.168.0.100:5000/endpoint',
            'event': 'actions.katello.content_view.promote_succeeded.event.foreman',
            'http_method': 'POST',
            'http_content_type': 'application/json',
            'webhook_template': {'id': 100},
            'http_headers': '{"Authorization":"Bearer test-token-12345"}',
            'enabled': True,
            'verify_ssl': True
        }

        webhook_id = self.setup.create_or_update_webhook(template_id=100)
        self.assertEqual(webhook_id, 400)
        mock_put.assert_not_called()

    @patch.object(SatelliteWebhookSetup, '_api_put')
    @patch.object(SatelliteWebhookSetup, 'get_webhook')
    def test_update_webhook_on_token_change(self, mock_get, mock_put):
        """Test updating Webhook when Bearer token changes"""
        mock_get.return_value = {
            'id': 400,
            'name': 'EDA-Content-View-Promote',
            'target_url': 'http://192.168.0.100:5000/endpoint',
            'event': 'actions.katello.content_view.promote_succeeded.event.foreman',
            'http_method': 'POST',
            'http_content_type': 'application/json',
            'webhook_template': {'id': 100},
            'http_headers': '{"Authorization":"Bearer old-token"}',  # Different token
            'enabled': True,
            'verify_ssl': True
        }
        mock_put.return_value = {}

        webhook_id = self.setup.create_or_update_webhook(template_id=100)
        self.assertEqual(webhook_id, 400)
        # Should trigger update due to token difference
        mock_put.assert_called_once()

    @patch.object(SatelliteWebhookSetup, '_api_put')
    @patch.object(SatelliteWebhookSetup, 'get_webhook')
    def test_normalize_event_in_comparison(self, mock_get, mock_put):
        """Test event name normalization during comparison"""
        # Existing has .event.foreman suffix, desired does not
        mock_get.return_value = {
            'id': 400,
            'name': 'EDA-Content-View-Promote',
            'target_url': 'http://192.168.0.100:5000/endpoint',
            'event': 'actions.katello.content_view.promote_succeeded.event.foreman',
            'http_method': 'POST',
            'http_content_type': 'application/json',
            'webhook_template': {'id': 100},
            'http_headers': '{"Authorization":"Bearer test-token-12345"}',
            'enabled': True
        }

        webhook_id = self.setup.create_or_update_webhook(template_id=100)
        # Should not trigger update due to event name difference
        mock_put.assert_not_called()

    def test_dry_run_mode(self):
        """Test dry-run mode prevents actual API calls"""
        dry_run_setup = SatelliteWebhookSetup(
            satellite_url='https://satellite.example.com',
            username='admin',
            password='password',
            webhook_token='token',
            ansible1_ip='192.168.0.100',
            dry_run=True
        )

        result = dry_run_setup._api_post('/api/test', {'data': 'test'})
        self.assertEqual(result, {})

        result = dry_run_setup._api_put('/api/test/1', {'data': 'test'})
        self.assertEqual(result, {})


class TestHelperFunctions(unittest.TestCase):
    """Test helper functions"""

    @patch('subprocess.run')
    def test_get_ansible1_ip_success(self, mock_run):
        """Test successful ansible-1 IP retrieval"""
        get_ansible1_ip = setup_satellite_webhook.get_ansible1_ip

        # Create mock config file
        import tempfile
        with tempfile.NamedTemporaryFile(mode='w', suffix='.env', delete=False) as f:
            f.write('BASTION_USER=user1\n')
            f.write('BASTION_HOST=ansible-1.example.com\n')
            f.write('BASTION_PORT=22\n')
            config_file = f.name

        try:
            mock_run.return_value = Mock(
                returncode=0,
                stdout='192.168.0.100\n',
                stderr=''
            )

            ip = get_ansible1_ip(config_file, 'satellite.example.com')
            self.assertEqual(ip, '192.168.0.100')

        finally:
            Path(config_file).unlink()

    def test_load_webhook_template_success(self):
        """Test successful template loading"""
        load_webhook_template = setup_satellite_webhook.load_webhook_template

        import tempfile
        with tempfile.NamedTemporaryFile(mode='w', suffix='.erb', delete=False) as f:
            f.write('<%# template content %>\n')
            f.write('test erb\n')
            template_file = f.name

        try:
            content = load_webhook_template(template_file)
            self.assertIn('template content', content)
            self.assertIn('test erb', content)

        finally:
            Path(template_file).unlink()


if __name__ == '__main__':
    unittest.main()
