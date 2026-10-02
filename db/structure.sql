SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


--
-- Name: assign_business_id_from_guc(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assign_business_id_from_guc() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.business_id := current_setting('app.business_id')::uuid;
  RETURN NEW;
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: active_storage_attachments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_attachments (
    id bigint NOT NULL,
    name character varying NOT NULL,
    record_type character varying NOT NULL,
    record_id uuid NOT NULL,
    blob_id bigint NOT NULL,
    created_at timestamp(6) without time zone NOT NULL
);


--
-- Name: active_storage_attachments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_attachments_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_attachments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_attachments_id_seq OWNED BY public.active_storage_attachments.id;


--
-- Name: active_storage_blobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_blobs (
    id bigint NOT NULL,
    key character varying NOT NULL,
    filename character varying NOT NULL,
    content_type character varying,
    metadata text,
    service_name character varying NOT NULL,
    byte_size bigint NOT NULL,
    checksum character varying,
    created_at timestamp(6) without time zone NOT NULL
);


--
-- Name: active_storage_blobs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_blobs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_blobs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_blobs_id_seq OWNED BY public.active_storage_blobs.id;


--
-- Name: active_storage_variant_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_variant_records (
    id bigint NOT NULL,
    blob_id bigint NOT NULL,
    variation_digest character varying NOT NULL
);


--
-- Name: active_storage_variant_records_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_variant_records_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_variant_records_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_variant_records_id_seq OWNED BY public.active_storage_variant_records.id;


--
-- Name: ar_internal_metadata; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ar_internal_metadata (
    key character varying NOT NULL,
    value character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: audit_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_logs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    business_id uuid NOT NULL,
    action character varying NOT NULL,
    resource character varying NOT NULL,
    resource_id character varying,
    actor_id uuid,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);

ALTER TABLE ONLY public.audit_logs FORCE ROW LEVEL SECURITY;


--
-- Name: bento_consequence_ledger; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bento_consequence_ledger (
    id bigint NOT NULL,
    business_id uuid NOT NULL,
    user_message_id uuid,
    said text NOT NULL,
    predicted text NOT NULL,
    actual text,
    shape character varying DEFAULT 'other'::character varying NOT NULL,
    checked_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);

ALTER TABLE ONLY public.bento_consequence_ledger FORCE ROW LEVEL SECURITY;


--
-- Name: bento_consequence_ledger_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.bento_consequence_ledger_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: bento_consequence_ledger_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.bento_consequence_ledger_id_seq OWNED BY public.bento_consequence_ledger.id;


--
-- Name: bento_dream_revisions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bento_dream_revisions (
    id bigint NOT NULL,
    business_id uuid NOT NULL,
    kind character varying NOT NULL,
    old_text text,
    new_text text NOT NULL,
    reason text NOT NULL,
    model character varying NOT NULL,
    beliefs_digest character varying NOT NULL,
    status integer DEFAULT 0 NOT NULL,
    applied_at timestamp(6) without time zone,
    applied_by_id uuid,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: bento_dream_revisions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.bento_dream_revisions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: bento_dream_revisions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.bento_dream_revisions_id_seq OWNED BY public.bento_dream_revisions.id;


--
-- Name: bento_files; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bento_files (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    business_id uuid NOT NULL,
    user_id uuid,
    name character varying NOT NULL,
    note text,
    content_type character varying,
    byte_size bigint,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);

ALTER TABLE ONLY public.bento_files FORCE ROW LEVEL SECURITY;


--
-- Name: bento_long_term_memories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bento_long_term_memories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    business_id uuid NOT NULL,
    period date NOT NULL,
    summary text NOT NULL,
    body text NOT NULL,
    pruned_through timestamp(6) without time zone NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);

ALTER TABLE ONLY public.bento_long_term_memories FORCE ROW LEVEL SECURITY;


--
-- Name: bento_message_sync_sequence; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.bento_message_sync_sequence
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: bento_messages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bento_messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    business_id uuid NOT NULL,
    user_id uuid,
    role character varying NOT NULL,
    content text NOT NULL,
    reasoning_content text,
    model character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    sync_sequence bigint DEFAULT nextval('public.bento_message_sync_sequence'::regclass) NOT NULL,
    generation_status character varying,
    generation_error text,
    original_message_id uuid
);

ALTER TABLE ONLY public.bento_messages FORCE ROW LEVEL SECURITY;


--
-- Name: bento_sync_states; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bento_sync_states (
    id bigint NOT NULL,
    key character varying NOT NULL,
    value character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: bento_sync_states_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.bento_sync_states_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: bento_sync_states_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.bento_sync_states_id_seq OWNED BY public.bento_sync_states.id;


--
-- Name: businesses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.businesses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name character varying NOT NULL,
    settings jsonb DEFAULT '{}'::jsonb NOT NULL,
    currency character varying DEFAULT 'BRL'::character varying NOT NULL,
    timezone character varying DEFAULT 'America/Sao_Paulo'::character varying NOT NULL,
    active boolean DEFAULT true NOT NULL,
    discarded_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: integration_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.integration_settings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    business_id uuid NOT NULL,
    provider_key character varying NOT NULL,
    credentials jsonb,
    enabled boolean DEFAULT true NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);

ALTER TABLE ONLY public.integration_settings FORCE ROW LEVEL SECURITY;


--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version character varying NOT NULL
);


--
-- Name: tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    business_id uuid NOT NULL,
    user_id uuid NOT NULL,
    scope character varying NOT NULL,
    name character varying NOT NULL,
    token_digest character varying NOT NULL,
    expires_at timestamp(6) without time zone,
    last_used_at timestamp(6) without time zone,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    business_id uuid NOT NULL,
    name character varying NOT NULL,
    email character varying NOT NULL,
    role character varying DEFAULT 'owner'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    encrypted_password character varying DEFAULT ''::character varying NOT NULL,
    reset_password_token character varying,
    reset_password_sent_at timestamp(6) without time zone,
    sign_in_count integer DEFAULT 0 NOT NULL,
    current_sign_in_at timestamp(6) without time zone,
    last_sign_in_at timestamp(6) without time zone,
    current_sign_in_ip character varying,
    last_sign_in_ip character varying,
    failed_attempts integer DEFAULT 0 NOT NULL,
    unlock_token character varying,
    locked_at timestamp(6) without time zone,
    active boolean DEFAULT true NOT NULL,
    covert_mode boolean DEFAULT false NOT NULL,
    read_only boolean DEFAULT false NOT NULL,
    CONSTRAINT users_role_is_valid CHECK (((role)::text = ANY (ARRAY[('owner'::character varying)::text, ('cashier'::character varying)::text, ('kitchen'::character varying)::text])))
);


--
-- Name: active_storage_attachments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments ALTER COLUMN id SET DEFAULT nextval('public.active_storage_attachments_id_seq'::regclass);


--
-- Name: active_storage_blobs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_blobs ALTER COLUMN id SET DEFAULT nextval('public.active_storage_blobs_id_seq'::regclass);


--
-- Name: active_storage_variant_records id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records ALTER COLUMN id SET DEFAULT nextval('public.active_storage_variant_records_id_seq'::regclass);


--
-- Name: bento_consequence_ledger id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_consequence_ledger ALTER COLUMN id SET DEFAULT nextval('public.bento_consequence_ledger_id_seq'::regclass);


--
-- Name: bento_dream_revisions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_dream_revisions ALTER COLUMN id SET DEFAULT nextval('public.bento_dream_revisions_id_seq'::regclass);


--
-- Name: bento_sync_states id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_sync_states ALTER COLUMN id SET DEFAULT nextval('public.bento_sync_states_id_seq'::regclass);


--
-- Name: active_storage_attachments active_storage_attachments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments
    ADD CONSTRAINT active_storage_attachments_pkey PRIMARY KEY (id);


--
-- Name: active_storage_blobs active_storage_blobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_blobs
    ADD CONSTRAINT active_storage_blobs_pkey PRIMARY KEY (id);


--
-- Name: active_storage_variant_records active_storage_variant_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT active_storage_variant_records_pkey PRIMARY KEY (id);


--
-- Name: ar_internal_metadata ar_internal_metadata_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ar_internal_metadata
    ADD CONSTRAINT ar_internal_metadata_pkey PRIMARY KEY (key);


--
-- Name: audit_logs audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_pkey PRIMARY KEY (id);


--
-- Name: bento_consequence_ledger bento_consequence_ledger_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_consequence_ledger
    ADD CONSTRAINT bento_consequence_ledger_pkey PRIMARY KEY (id);


--
-- Name: bento_dream_revisions bento_dream_revisions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_dream_revisions
    ADD CONSTRAINT bento_dream_revisions_pkey PRIMARY KEY (id);


--
-- Name: bento_files bento_files_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_files
    ADD CONSTRAINT bento_files_pkey PRIMARY KEY (id);


--
-- Name: bento_long_term_memories bento_long_term_memories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_long_term_memories
    ADD CONSTRAINT bento_long_term_memories_pkey PRIMARY KEY (id);


--
-- Name: bento_messages bento_messages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_messages
    ADD CONSTRAINT bento_messages_pkey PRIMARY KEY (id);


--
-- Name: bento_sync_states bento_sync_states_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_sync_states
    ADD CONSTRAINT bento_sync_states_pkey PRIMARY KEY (id);


--
-- Name: businesses businesses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.businesses
    ADD CONSTRAINT businesses_pkey PRIMARY KEY (id);


--
-- Name: integration_settings integration_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.integration_settings
    ADD CONSTRAINT integration_settings_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: tokens tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tokens
    ADD CONSTRAINT tokens_pkey PRIMARY KEY (id);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: idx_on_business_id_shape_created_at_faa562b1d3; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_on_business_id_shape_created_at_faa562b1d3 ON public.bento_consequence_ledger USING btree (business_id, shape, created_at);


--
-- Name: index_active_storage_attachments_on_blob_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_active_storage_attachments_on_blob_id ON public.active_storage_attachments USING btree (blob_id);


--
-- Name: index_active_storage_attachments_uniqueness; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_attachments_uniqueness ON public.active_storage_attachments USING btree (record_type, record_id, name, blob_id);


--
-- Name: index_active_storage_blobs_on_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_blobs_on_key ON public.active_storage_blobs USING btree (key);


--
-- Name: index_active_storage_variant_records_uniqueness; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_variant_records_uniqueness ON public.active_storage_variant_records USING btree (blob_id, variation_digest);


--
-- Name: index_audit_logs_on_action; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_audit_logs_on_action ON public.audit_logs USING btree (action);


--
-- Name: index_audit_logs_on_business_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_audit_logs_on_business_id ON public.audit_logs USING btree (business_id);


--
-- Name: index_audit_logs_on_business_id_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_audit_logs_on_business_id_and_created_at ON public.audit_logs USING btree (business_id, created_at);


--
-- Name: index_bento_consequence_ledger_on_business_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_consequence_ledger_on_business_id ON public.bento_consequence_ledger USING btree (business_id);


--
-- Name: index_bento_consequence_ledger_on_user_message_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_consequence_ledger_on_user_message_id ON public.bento_consequence_ledger USING btree (user_message_id);


--
-- Name: index_bento_dream_revisions_on_applied_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_dream_revisions_on_applied_by_id ON public.bento_dream_revisions USING btree (applied_by_id);


--
-- Name: index_bento_dream_revisions_on_business_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_dream_revisions_on_business_id ON public.bento_dream_revisions USING btree (business_id);


--
-- Name: index_bento_dream_revisions_on_business_id_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_dream_revisions_on_business_id_and_created_at ON public.bento_dream_revisions USING btree (business_id, created_at);


--
-- Name: index_bento_dream_revisions_on_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_dream_revisions_on_status ON public.bento_dream_revisions USING btree (status);


--
-- Name: index_bento_files_on_business_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_files_on_business_id ON public.bento_files USING btree (business_id);


--
-- Name: index_bento_files_on_business_id_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_files_on_business_id_and_created_at ON public.bento_files USING btree (business_id, created_at);


--
-- Name: index_bento_files_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_files_on_user_id ON public.bento_files USING btree (user_id);


--
-- Name: index_bento_long_term_memories_on_business_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_long_term_memories_on_business_id ON public.bento_long_term_memories USING btree (business_id);


--
-- Name: index_bento_long_term_memories_on_business_id_and_period; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_bento_long_term_memories_on_business_id_and_period ON public.bento_long_term_memories USING btree (business_id, period);


--
-- Name: index_bento_messages_on_business_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_messages_on_business_id ON public.bento_messages USING btree (business_id);


--
-- Name: index_bento_messages_on_business_id_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_messages_on_business_id_and_created_at ON public.bento_messages USING btree (business_id, created_at);


--
-- Name: index_bento_messages_on_created_at_and_sync_sequence; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_messages_on_created_at_and_sync_sequence ON public.bento_messages USING btree (created_at, sync_sequence);


--
-- Name: index_bento_messages_on_original_message_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_bento_messages_on_original_message_id ON public.bento_messages USING btree (original_message_id) WHERE (original_message_id IS NOT NULL);


--
-- Name: index_bento_messages_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_bento_messages_on_user_id ON public.bento_messages USING btree (user_id);


--
-- Name: index_bento_sync_states_on_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_bento_sync_states_on_key ON public.bento_sync_states USING btree (key);


--
-- Name: index_integration_settings_on_business_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_integration_settings_on_business_id ON public.integration_settings USING btree (business_id);


--
-- Name: index_integration_settings_on_business_id_and_provider_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_integration_settings_on_business_id_and_provider_key ON public.integration_settings USING btree (business_id, provider_key);


--
-- Name: index_tokens_on_business_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_tokens_on_business_id ON public.tokens USING btree (business_id);


--
-- Name: index_tokens_on_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_tokens_on_token_digest ON public.tokens USING btree (token_digest);


--
-- Name: index_tokens_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_tokens_on_user_id ON public.tokens USING btree (user_id);


--
-- Name: index_users_on_business_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_users_on_business_id ON public.users USING btree (business_id);


--
-- Name: index_users_on_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_users_on_email ON public.users USING btree (email);


--
-- Name: index_users_on_reset_password_token; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_users_on_reset_password_token ON public.users USING btree (reset_password_token);


--
-- Name: index_users_on_unlock_token; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_users_on_unlock_token ON public.users USING btree (unlock_token);


--
-- Name: audit_logs audit_logs_set_business_id; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_logs_set_business_id BEFORE INSERT ON public.audit_logs FOR EACH ROW EXECUTE FUNCTION public.assign_business_id_from_guc();


--
-- Name: bento_files bento_files_set_business_id; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER bento_files_set_business_id BEFORE INSERT ON public.bento_files FOR EACH ROW EXECUTE FUNCTION public.assign_business_id_from_guc();


--
-- Name: bento_long_term_memories bento_long_term_memories_set_business_id; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER bento_long_term_memories_set_business_id BEFORE INSERT ON public.bento_long_term_memories FOR EACH ROW EXECUTE FUNCTION public.assign_business_id_from_guc();


--
-- Name: bento_messages bento_messages_set_business_id; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER bento_messages_set_business_id BEFORE INSERT ON public.bento_messages FOR EACH ROW EXECUTE FUNCTION public.assign_business_id_from_guc();


--
-- Name: integration_settings integration_settings_set_business_id; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER integration_settings_set_business_id BEFORE INSERT ON public.integration_settings FOR EACH ROW EXECUTE FUNCTION public.assign_business_id_from_guc();


--
-- Name: bento_dream_revisions fk_rails_06076b659c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_dream_revisions
    ADD CONSTRAINT fk_rails_06076b659c FOREIGN KEY (business_id) REFERENCES public.businesses(id);


--
-- Name: integration_settings fk_rails_10f8876694; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.integration_settings
    ADD CONSTRAINT fk_rails_10f8876694 FOREIGN KEY (business_id) REFERENCES public.businesses(id);


--
-- Name: bento_messages fk_rails_2d7039b2d4; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_messages
    ADD CONSTRAINT fk_rails_2d7039b2d4 FOREIGN KEY (business_id) REFERENCES public.businesses(id);


--
-- Name: audit_logs fk_rails_5973e49273; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT fk_rails_5973e49273 FOREIGN KEY (business_id) REFERENCES public.businesses(id);


--
-- Name: bento_messages fk_rails_65dffe3906; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_messages
    ADD CONSTRAINT fk_rails_65dffe3906 FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: bento_files fk_rails_8d176d32f0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_files
    ADD CONSTRAINT fk_rails_8d176d32f0 FOREIGN KEY (business_id) REFERENCES public.businesses(id);


--
-- Name: active_storage_variant_records fk_rails_993965df05; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT fk_rails_993965df05 FOREIGN KEY (blob_id) REFERENCES public.active_storage_blobs(id);


--
-- Name: bento_dream_revisions fk_rails_abeda72eab; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_dream_revisions
    ADD CONSTRAINT fk_rails_abeda72eab FOREIGN KEY (applied_by_id) REFERENCES public.users(id);


--
-- Name: tokens fk_rails_ac8a5d0441; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tokens
    ADD CONSTRAINT fk_rails_ac8a5d0441 FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: active_storage_attachments fk_rails_c3b3935057; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments
    ADD CONSTRAINT fk_rails_c3b3935057 FOREIGN KEY (blob_id) REFERENCES public.active_storage_blobs(id);


--
-- Name: tokens fk_rails_ceb21ae632; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tokens
    ADD CONSTRAINT fk_rails_ceb21ae632 FOREIGN KEY (business_id) REFERENCES public.businesses(id);


--
-- Name: bento_long_term_memories fk_rails_d471a1791e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_long_term_memories
    ADD CONSTRAINT fk_rails_d471a1791e FOREIGN KEY (business_id) REFERENCES public.businesses(id);


--
-- Name: bento_files fk_rails_ecf61777fe; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bento_files
    ADD CONSTRAINT fk_rails_ecf61777fe FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: users fk_rails_ffa8fa13ef; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT fk_rails_ffa8fa13ef FOREIGN KEY (business_id) REFERENCES public.businesses(id);


--
-- Name: audit_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

--
-- Name: bento_consequence_ledger; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bento_consequence_ledger ENABLE ROW LEVEL SECURITY;

--
-- Name: bento_dream_revisions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bento_dream_revisions ENABLE ROW LEVEL SECURITY;

--
-- Name: bento_files; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bento_files ENABLE ROW LEVEL SECURITY;

--
-- Name: bento_long_term_memories; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bento_long_term_memories ENABLE ROW LEVEL SECURITY;

--
-- Name: bento_messages; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bento_messages ENABLE ROW LEVEL SECURITY;

--
-- Name: integration_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.integration_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: audit_logs tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.audit_logs USING ((business_id = (current_setting('app.business_id'::text))::uuid)) WITH CHECK ((business_id = (current_setting('app.business_id'::text))::uuid));


--
-- Name: bento_consequence_ledger tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.bento_consequence_ledger USING ((business_id = (current_setting('app.business_id'::text))::uuid)) WITH CHECK ((business_id = (current_setting('app.business_id'::text))::uuid));


--
-- Name: bento_dream_revisions tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.bento_dream_revisions USING ((business_id = (current_setting('app.business_id'::text))::uuid)) WITH CHECK ((business_id = (current_setting('app.business_id'::text))::uuid));


--
-- Name: bento_files tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.bento_files USING ((business_id = (current_setting('app.business_id'::text))::uuid)) WITH CHECK ((business_id = (current_setting('app.business_id'::text))::uuid));


--
-- Name: bento_long_term_memories tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.bento_long_term_memories USING ((business_id = (current_setting('app.business_id'::text))::uuid)) WITH CHECK ((business_id = (current_setting('app.business_id'::text))::uuid));


--
-- Name: bento_messages tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.bento_messages USING ((business_id = (current_setting('app.business_id'::text))::uuid)) WITH CHECK ((business_id = (current_setting('app.business_id'::text))::uuid));


--
-- Name: integration_settings tenant_isolation; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tenant_isolation ON public.integration_settings USING ((business_id = (current_setting('app.business_id'::text))::uuid)) WITH CHECK ((business_id = (current_setting('app.business_id'::text))::uuid));


--
-- PostgreSQL database dump complete
--

SET search_path TO "$user", public;

INSERT INTO "schema_migrations" (version) VALUES
('20261002050000'),
('20261001040000'),
('20260926000000'),
('20260925010000'),
('20260924010000'),
('20260924000003'),
('20260924000002'),
('20260924000001'),
('20260924000000'),
('20260923010000'),
('20260923000000'),
('20260922000000'),
('20260809020000'),
('20260807120001'),
('20260804003452'),
('20260803231900'),
('20260803231459'),
('20260803231458'),
('20260803201000'),
('20260803200000');

