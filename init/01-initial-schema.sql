-- Flux World Analytics Schema
-- Optimized for dotpath-serialized WorldEvents and conversational queries via Claude MCP
-- Zero-maintenance schema that handles any WorldEvent structure automatically

-- Create the main database
CREATE DATABASE IF NOT EXISTS flux_world;
USE flux_world;

-- Main table for all WorldEvents with dotpath-flattened payloads
-- Single table design eliminates joins and supports unlimited event types
CREATE TABLE world_event (
    -- Core WorldEvent fields (always present)
    id String,
    ts DateTime64(3),
    type String,
    location String,  -- PlaceURN
    actor Nullable(String),  -- ActorURN
    trace String,
    
    -- Spatial enrichment for geographic conversations
    coordinates_x Nullable(Float64),
    coordinates_y Nullable(Float64),
    ecosystem Nullable(String),  -- EcosystemURN
    
    -- Dotpath-flattened payload as JSON string
    -- Your serialize() function automatically handles any nested structure:
    -- - WeatherDidChange: payload.from.temperature, payload.to.temperature, etc.
    -- - ResourcesDidChange: payload.from.flux:resource:*, payload.to.flux:resource:*, etc.
    -- - Movement events: payload.destination, payload.origin, etc.
    -- - Any future event types work automatically
    flattened_payload String,
    
    -- Metadata
    created_at DateTime64(3) DEFAULT now()
) ENGINE = MergeTree()
-- Optimize for conversational query patterns
ORDER BY (type, ts)
-- Partition by day for efficient time-based queries
PARTITION BY toYYYYMMDD(ts)
-- TTL for data retention (adjust based on needs)
TTL ts + INTERVAL 90 DAY;

-- Index for ecosystem-based conversations
-- "Show me all jungle weather patterns"
ALTER TABLE world_event ADD INDEX ecosystem_idx ecosystem TYPE bloom_filter GRANULARITY 1;

-- Index for location-based conversations  
-- "What happened at this specific place?"
ALTER TABLE world_event ADD INDEX location_idx location TYPE bloom_filter GRANULARITY 1;

-- Index for actor-based conversations
-- "Show me all player actions"
ALTER TABLE world_event ADD INDEX actor_idx actor TYPE bloom_filter GRANULARITY 1;

-- Materialized view for weather conversations
-- Pre-extracts common weather fields for fast Claude queries
CREATE MATERIALIZED VIEW weather_conversations
ENGINE = MergeTree()
ORDER BY (ecosystem, ts)
PARTITION BY toYYYYMMDD(ts)
AS SELECT 
    id,
    ts,
    location,
    coordinates_x,
    coordinates_y,
    ecosystem,
    
    -- Extract weather data using dotpath structure
    JSONExtractFloat(flattened_payload, 'payload.to.temperature') as current_temp,
    JSONExtractFloat(flattened_payload, 'payload.from.temperature') as previous_temp,
    JSONExtractFloat(flattened_payload, 'payload.to.pressure') as current_pressure,
    JSONExtractFloat(flattened_payload, 'payload.from.pressure') as previous_pressure,
    JSONExtractFloat(flattened_payload, 'payload.to.humidity') as current_humidity,
    JSONExtractFloat(flattened_payload, 'payload.from.humidity') as previous_humidity,
    JSONExtractFloat(flattened_payload, 'payload.to.precipitation') as current_precipitation,
    JSONExtractFloat(flattened_payload, 'payload.to.ppfd') as current_ppfd,
    JSONExtractFloat(flattened_payload, 'payload.to.clouds') as current_clouds,
    
    -- Computed fields for conversational analysis
    current_temp - previous_temp as temp_change,
    current_pressure - previous_pressure as pressure_change,
    current_humidity - previous_humidity as humidity_change
FROM world_event
WHERE type = 'place:weather:changed';

-- Materialized view for resource conversations  
-- Pre-extracts resource change data for economic analysis
CREATE MATERIALIZED VIEW resource_conversations
ENGINE = MergeTree()
ORDER BY (ecosystem, ts)
PARTITION BY toYYYYMMDD(ts)
AS SELECT
    id,
    ts,
    location,
    coordinates_x,
    coordinates_y,
    ecosystem,
    
    -- Resource data (structure depends on your ResourceNodes format)
    JSONExtractString(flattened_payload, 'payload.from') as resources_before,
    JSONExtractString(flattened_payload, 'payload.to') as resources_after,
    
    -- Will need to be customized based on your actual ResourceNodes structure
    -- For now, storing as strings for flexible querying
    flattened_payload as resource_details
FROM world_event
WHERE type = 'place:resources:changed';

-- Materialized view for movement conversations
-- Tracks player/actor movement patterns between locations
CREATE MATERIALIZED VIEW movement_conversations
ENGINE = MergeTree()
ORDER BY (actor, ts)
PARTITION BY toYYYYMMDD(ts)
AS SELECT
    id,
    ts,
    location as origin_location,
    actor,
    coordinates_x as origin_x,
    coordinates_y as origin_y,
    ecosystem as origin_ecosystem,
    
    -- Movement destinations
    JSONExtractString(flattened_payload, 'payload.destination') as destination_location,
    JSONExtractString(flattened_payload, 'payload.origin') as movement_origin
FROM world_event
WHERE type IN ('actor:moved', 'actor:arrived', 'actor:departed')
AND actor IS NOT NULL;

-- Materialized view for lookup/interaction conversations
-- Tracks what players are examining/interacting with
CREATE MATERIALIZED VIEW interaction_conversations  
ENGINE = MergeTree()
ORDER BY (actor, ts)
PARTITION BY toYYYYMMDD(ts)
AS SELECT
    id,
    ts,
    location,
    actor,
    coordinates_x,
    coordinates_y,
    ecosystem,
    type as interaction_type,
    
    -- Extract target of interaction
    JSONExtractString(flattened_payload, 'payload.target') as interaction_target
FROM world_event
WHERE type LIKE 'actor:looked:%'
AND actor IS NOT NULL;

-- Anti-equilibrium weather analysis view
-- Helps validate that weather systems maintain dynamics
CREATE VIEW weather_dynamics_analysis AS
SELECT 
    ecosystem,
    toStartOfHour(ts) as hour,
    
    -- Weather variance indicators (anti-equilibrium validation)
    stddevPop(current_temp) as temp_variance,
    stddevPop(current_pressure) as pressure_variance, 
    stddevPop(current_humidity) as humidity_variance,
    
    -- Change magnitude (should never be zero for sustained periods)
    avg(abs(temp_change)) as avg_temp_change,
    avg(abs(pressure_change)) as avg_pressure_change,
    avg(abs(humidity_change)) as avg_humidity_change,
    
    -- Data points
    count() as weather_events,
    min(ts) as period_start,
    max(ts) as period_end
FROM weather_conversations
GROUP BY ecosystem, hour
ORDER BY ecosystem, hour DESC;

-- Ecosystem health summary for strategic conversations
CREATE VIEW ecosystem_health_summary AS
SELECT 
    ecosystem,
    toStartOfDay(ts) as day,
    
    -- Activity levels
    countIf(type LIKE 'place:weather:%') as weather_events,
    countIf(type LIKE 'place:resources:%') as resource_events,  
    countIf(type LIKE 'actor:%') as player_events,
    
    -- Unique locations and players
    uniqExact(location) as active_locations,
    uniqExactIf(actor, actor IS NOT NULL) as active_players,
    
    -- Time span
    min(ts) as day_start,
    max(ts) as day_end
FROM world_event
GROUP BY ecosystem, day
ORDER BY ecosystem, day DESC;

-- Performance monitoring view for operational conversations
CREATE VIEW performance_monitoring AS
SELECT
    type as event_type,
    toStartOfMinute(ts) as minute,
    count() as event_count,
    
    -- Size analysis of flattened payloads
    avg(length(flattened_payload)) as avg_payload_size,
    max(length(flattened_payload)) as max_payload_size,
    
    -- Spatial distribution
    uniqExact(ecosystem) as ecosystems_affected,
    uniqExact(location) as locations_affected
FROM world_event
GROUP BY event_type, minute
ORDER BY event_type, minute DESC;

-- Create users for different access patterns
-- World Server user for ingestion
CREATE USER IF NOT EXISTS world_server 
IDENTIFIED BY '${WORLD_SERVER_PASSWORD:-secure_world_server_password}'
SETTINGS PROFILE 'ingestion';

-- Claude MCP user for read-only analytics
CREATE USER IF NOT EXISTS analytics_user
IDENTIFIED BY '${ANALYTICS_PASSWORD:-secure_analytics_password}' 
SETTINGS PROFILE 'analytics';

-- Grant permissions
GRANT INSERT, SELECT ON flux_world.world_event TO world_server;
GRANT SELECT ON flux_world.* TO analytics_user;

-- Create sample data structure documentation
INSERT INTO world_event (
    id, ts, type, location, actor, trace, 
    coordinates_x, coordinates_y, ecosystem, flattened_payload
) VALUES 
(
    'sample-weather-001',
    now(),
    'place:weather:changed', 
    'flux:place:forest:sample',
    NULL,
    'sample-trace-001',
    1250.5,
    890.3, 
    'flux:eco:forest:temperate',
    '{"id":"sample-weather-001","ts":"2025-01-01T12:00:00.000Z","type":"place:weather:changed","location":"flux:place:forest:sample","payload.from.temperature":20,"payload.from.pressure":1013,"payload.from.humidity":60,"payload.to.temperature":25,"payload.to.pressure":1015,"payload.to.humidity":65}'
);

-- Performance optimization settings
-- Optimize for analytics workload
SET max_memory_usage = 20000000000;
SET max_bytes_before_external_group_by = 20000000000;

-- Success message
SELECT 'Flux World Analytics schema initialized successfully!' as status,
       'Zero-maintenance dotpath-flattened WorldEvent storage ready' as message,
       'Claude MCP conversational queries enabled' as capability;
